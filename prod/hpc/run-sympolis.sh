#!/bin/bash
# Set to the release tag by the release pipeline, so a released script installs and runs that release
VERSION="main"
WORKFLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPOSITORY="https://github.com/dfg-sos/sympolis.git"
SYMPOLIS_IMAGE="ghcr.io/dfg-sos/sympolis"
FORMAT_ONTOLOGY="https://dfg-sos.github.io/ontologies/eo-formats"
SLURM_TIME="23:59:59"
SLURM_MAX_JOBS="${SYMPOLIS_MAX_JOBS:-50}"
SLURM_POLLING_WAIT="${SYMPOLIS_POLLING_WAIT:-1}"
RETRY_COUNT="${SYMPOLIS_RETRY_COUNT:-2}"
TMPDIR="${TMPDIR:-/tmp}"
# With --runner cwltool: sos-cwl-runner (cwltool with a run trace), pinned to this release
CWLTOOL_RUNNER_VERSION="v0.4.2"
CWLTOOL_RUNNER_REPOSITORY="https://github.com/dfg-sos/file-format-aware-cwl-runner"
CWLTOOL_RUNNER_VENV="$WORKFLOW_DIR/runner-$CWLTOOL_RUNNER_VERSION"
if [ "$VERSION" = "main" ]; then
    DEFAULT_IMAGE_TAG="latest"
else
    DEFAULT_IMAGE_TAG="${VERSION#v}"
fi

usage() {
    cat <<EOF
Usage: $(basename "$0") [--profile] [--local] [--runner toil|cwltool] [--image-tag <TAG>] [--preset <PRESET_FILE>] <INPUT_FILE>
       $(basename "$0") [--profile] [--local] [--runner toil|cwltool] [--image-tag <TAG>] --job <JOB_FILE>
       $(basename "$0") --update
  <INPUT_FILE>  Vector file (.gpkg) or shapefile (.shp) holding the settlement polygons
  --preset      Job file holding the parameters of the run, its input being replaced by <INPUT_FILE>.
                Defaults to $WORKFLOW_DIR/jobs/default.yml
  --job         Complete job file, run as is. Cannot be combined with <INPUT_FILE> or --preset
  --profile     Keep the logs of every job instead of only those of failed jobs, and drop the
                results of the run. The stdout log of each job ends with a summary of its
                parameters, inputs, outputs and runtime
  --local       Run every job on this machine instead of submitting it to Slurm, e.g. within a
                Slurm job holding a whole node. Uses the CPUs of the Slurm allocation, or of the
                machine outside of Slurm
  --runner      toil (default) or cwltool: sos-cwl-runner $CWLTOOL_RUNNER_VERSION running the jobs in
                parallel on this machine (needs --local), installed into $CWLTOOL_RUNNER_VENV
                on first use. It writes trace.jsonl: per job its step, exit code, command time
                and peak memory, and the path of its stdout and stderr in trace.logs/
  --image-tag   Tag of the sympolis image run by the workflow steps, e.g. a release or 'edge' for
                the latest build of main. Defaults to $DEFAULT_IMAGE_TAG
  --update      Reinstall the workflow ($VERSION) and exit
Every run gets its own directory $WORKFLOW_DIR/output/<EXPERIMENT>/<RUN_ID> holding its job file,
its console output in toil.log (cwltool.log with --runner cwltool), the logs of its jobs in logs/ and, unless --profile is given, its
results.
To spare the Slurm controller, a run has at most $SLURM_MAX_JOBS jobs submitted at a time and queries
their state every $SLURM_POLLING_WAIT seconds. Set SYMPOLIS_MAX_JOBS and SYMPOLIS_POLLING_WAIT to change.
A failed job is retried $RETRY_COUNT times with doubled memory each time. Set SYMPOLIS_RETRY_COUNT to change.
EOF
}

die() {
    echo "Error: $1" >&2
    echo "Run $(basename "$0") --help for usage" >&2
    exit 1
}

require_value() {
    [ -n "$2" ] || die "$1 requires a value"
}

# Installs into the directory of this script. The workflow and the venv are replaced, the shipped
# presets and inputs are copied over the existing ones, keeping files added by the user and outputs.
install() {
    local source="$TMPDIR/sympolis"
    rm -rf "$source"
    git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$VERSION" "$REPOSITORY" "$source" || exit 1
    rm -rf "$WORKFLOW_DIR/Sympolis.cwl" "$WORKFLOW_DIR/cwl" "$WORKFLOW_DIR/venv"
    mkdir -p "$WORKFLOW_DIR/jobs" "$WORKFLOW_DIR/input"
    cp -r "$source/Sympolis.cwl" "$source/cwl" "$WORKFLOW_DIR"
    cp -r "$source/jobs/." "$WORKFLOW_DIR/jobs"
    cp -r "$source/data/input/." "$WORKFLOW_DIR/input"
    rm -rf "$source"
    module load python
    python -m venv "$WORKFLOW_DIR/venv"
    source "$WORKFLOW_DIR/venv/bin/activate"
    pip install --quiet --disable-pip-version-check "toil[cwl]" nodeenv
    nodeenv -p
    echo "Installation of $VERSION into $WORKFLOW_DIR complete"
    usage
}

# The venv is named after the release, so runs keep using the pinned one when the pin changes
install_cwltool_runner() {
    rm -rf "$CWLTOOL_RUNNER_VENV"
    module load python
    python -m venv "$CWLTOOL_RUNNER_VENV" || exit 1
    "$CWLTOOL_RUNNER_VENV/bin/pip" install --quiet --disable-pip-version-check \
        "sos-cwl-runner @ git+$CWLTOOL_RUNNER_REPOSITORY@$CWLTOOL_RUNNER_VERSION" || { rm -rf "$CWLTOOL_RUNNER_VENV"; exit 1; }
    echo "Installed sos-cwl-runner $CWLTOOL_RUNNER_VERSION into $CWLTOOL_RUNNER_VENV"
}

parse_args() {
    UPDATE=false
    PROFILE=false
    LOCAL=false
    RUNNER="toil"
    IMAGE_TAG="$DEFAULT_IMAGE_TAG"
    INPUT_FILE=""
    PRESET_FILE=""
    JOB_FILE=""
    while [[ $# -gt 0 ]]; do
        case $1 in
            --update)    UPDATE=true; shift ;;
            --profile)   PROFILE=true; shift ;;
            --local)     LOCAL=true; shift ;;
            --runner)    require_value "$@"; RUNNER="$2"; shift 2 ;;
            --image-tag) require_value "$@"; IMAGE_TAG="$2"; shift 2 ;;
            --preset)    require_value "$@"; PRESET_FILE="$2"; shift 2 ;;
            --job)       require_value "$@"; JOB_FILE="$2"; shift 2 ;;
            -h|--help)   usage; exit 0 ;;
            -*)          die "Unknown option $1" ;;
            *)
                [ -z "$INPUT_FILE" ] || die "More than one input file given"
                INPUT_FILE="$1"
                shift
                ;;
        esac
    done
    case $RUNNER in
        toil) ;;
        cwltool) $LOCAL || $UPDATE || die "--runner cwltool runs the jobs on this machine and needs --local" ;;
        *) die "Unknown runner $RUNNER, expected toil or cwltool" ;;
    esac
}

# Resolves the given files to absolute paths, names the experiment after them and gives the run its
# own directory within the one of the experiment
resolve_experiment() {
    if [ -n "$JOB_FILE" ]; then
        [ -z "$INPUT_FILE$PRESET_FILE" ] || die "--job cannot be combined with an input file or --preset"
        [ -f "$JOB_FILE" ] || die "Job file '$JOB_FILE' does not exist"
        JOB_FILE="$(realpath "$JOB_FILE")"
        EXPERIMENT_NAME="$(basename "$JOB_FILE" .yml)"
    else
        PRESET_FILE="${PRESET_FILE:-$WORKFLOW_DIR/jobs/default.yml}"
        [ -n "$INPUT_FILE" ] || die "Missing input file"
        [ -f "$INPUT_FILE" ] || die "Input file '$INPUT_FILE' does not exist"
        [ -f "$PRESET_FILE" ] || die "Preset file '$PRESET_FILE' does not exist"
        INPUT_FILE="$(realpath "$INPUT_FILE")"
        PRESET_FILE="$(realpath "$PRESET_FILE")"
        EXPERIMENT_NAME="$(basename "${INPUT_FILE%.*}")_$(basename "$PRESET_FILE" .yml)"
    fi
    # Runs of the same experiment starting in the same second, e.g. parallel repetitions, would
    # share a directory. mkdir fails if the directory exists, so each run claims its own.
    local base="$(date +%Y%m%d-%H%M%S)" n=1
    mkdir -p "$WORKFLOW_DIR/output/$EXPERIMENT_NAME" || exit 1
    RUN_ID="$base"
    until mkdir "$WORKFLOW_DIR/output/$EXPERIMENT_NAME/$RUN_ID" 2>/dev/null; do
        n=$((n + 1))
        RUN_ID="$base-$n"
    done
    OUTPUT_DIR="$WORKFLOW_DIR/output/$EXPERIMENT_NAME/$RUN_ID"
    LOG_DIR="$OUTPUT_DIR/logs"
}

# A job file cannot be combined with command line arguments, so the input file and the parameters
# of the preset are merged into one, dropping the input the preset ships with
write_job_file() {
    local key="vectorFile" format="GeoPackage"
    if [[ "$INPUT_FILE" == *.shp ]]; then
        key="shapefile"
        format="Shapefile"
    fi
    {
        echo "# Generated by run-sympolis.sh from $PRESET_FILE"
        echo "$key:"
        echo "  class: File"
        echo "  path: $INPUT_FILE"
        echo "  format: \"$FORMAT_ONTOLOGY#$format\""
        awk '/^[^[:space:]#]/ { skip = ($0 ~ /^(vectorFile|shapefile):/) } !skip' "$PRESET_FILE"
    } > "$1"
}

# dockerPull does not accept expressions, so the image of every tool running the sympolis image is
# replaced by a cwltool override, keyed by the URI of the tool
write_overrides() {
    {
        echo "cwltool:overrides:"
        for tool in $(grep -l "dockerPull: *$SYMPOLIS_IMAGE:" "$WORKFLOW_DIR"/cwl/*.cwl); do
            echo "  file://$tool:"
            echo "    requirements:"
            echo "      DockerRequirement:"
            echo "        dockerPull: $SYMPOLIS_IMAGE:$IMAGE_TAG"
        done
    } > "$1"
}

# cwltool runs every job on this machine, as many in parallel as their resource requirements allow.
# The trace records each job; the stdout and stderr of a tool go to trace.logs/<RUN_ID>/<job>/
run_cwltool() {
    local work="$TMPDIR/cwltool-$EXPERIMENT_NAME-$RUN_ID-$$"
    local options=(--singularity --parallel --outdir "$RESULT_DIR"
        --tmpdir-prefix "$work/tmp/" --tmp-outdir-prefix "$work/out/"
        --trace "$OUTPUT_DIR/trace.jsonl" --run-id "$RUN_ID")
    if [ "$IMAGE_TAG" != "latest" ]; then
        write_overrides "$OUTPUT_DIR/overrides.yml"
        options+=(--overrides "$OUTPUT_DIR/overrides.yml")
        echo "Running the workflow steps with $SYMPOLIS_IMAGE:$IMAGE_TAG"
    fi
    "$CWLTOOL_RUNNER_VENV/bin/sos-cwl-runner" "${options[@]}" "$WORKFLOW_DIR/Sympolis.cwl" "$JOB_FILE"
    local status=$?
    rm -rf "$work"
    return $status
}

# toil submits every job to Slurm, or runs it on this machine with --local
run_toil() {
    # Every run gets its own job store, so runs can execute in parallel
    local job_store="$TMPDIR/toil-$EXPERIMENT_NAME-$RUN_ID-$$"
    local options=(--singularity --jobStore "$job_store" --doubleMem True --retryCount "$RETRY_COUNT")
    if $LOCAL; then
        # toil would use every CPU of the machine, even those outside of the Slurm allocation
        options+=(--batchSystem single_machine --maxCores "${SLURM_CPUS_ON_NODE:-$(nproc)}" --workDir "$TMPDIR")
    else
        options+=(--batchSystem slurm --slurmTime "$SLURM_TIME")
        # toil submits every ready job and polls Slurm every second by default
        options+=(--maxJobs "$SLURM_MAX_JOBS" --statePollingWait "$SLURM_POLLING_WAIT")
    fi
    if $PROFILE; then
        # toil only keeps the logs of failed jobs by default
        options+=(--writeLogsFromAllJobs true)
    fi
    options+=(--writeLogs "$LOG_DIR" --outdir "$RESULT_DIR")
    if [ "$IMAGE_TAG" != "latest" ]; then
        write_overrides "$OUTPUT_DIR/overrides.yml"
        # toil prepulls the images named by the cwl files, ignoring the overrides
        options+=(--overrides "$OUTPUT_DIR/overrides.yml" --no-prepull)
        echo "Running the workflow steps with $SYMPOLIS_IMAGE:$IMAGE_TAG"
    fi
    toil-cwl-runner "${options[@]}" "$WORKFLOW_DIR/Sympolis.cwl" "$JOB_FILE"
}

run_workflow() {
    case $RUNNER in
        toil)    run_toil ;;
        cwltool) run_cwltool ;;
    esac
}

# Bash reads a script while running it, so editing the script during a run would corrupt the run.
# Wrapping the main part in a function makes bash parse all of it before the run starts.
main() {
    parse_args "$@"
    if $UPDATE || [ ! -d "$WORKFLOW_DIR/venv" ]; then
        install
        [ "$RUNNER" = "cwltool" ] && install_cwltool_runner
        exit 0
    fi
    if [ "$RUNNER" = "cwltool" ] && [ ! -x "$CWLTOOL_RUNNER_VENV/bin/sos-cwl-runner" ]; then
        install_cwltool_runner
    fi
    module load apptainer
    module load gcc # required by nodejs
    module load squashfs
    source "$WORKFLOW_DIR/venv/bin/activate"

    resolve_experiment
    mkdir -p "$OUTPUT_DIR"
    cd "$OUTPUT_DIR" || exit 1
    # The console output is kept with the run, including tracebacks that bypass the log of toil
    exec > >(tee "$OUTPUT_DIR/$RUNNER.log") 2>&1
    TEE_PID=$!
    RESULT_DIR="$OUTPUT_DIR"
    cleanup() {
        [ "$RESULT_DIR" = "$OUTPUT_DIR" ] || rm -rf "$RESULT_DIR"
        # Let tee write the last lines before the script ends
        exec >&- 2>&-
        wait "$TEE_PID"
    }
    trap cleanup EXIT
    if [ -z "$JOB_FILE" ]; then
        JOB_FILE="$OUTPUT_DIR/job.yml"
        write_job_file "$JOB_FILE"
    else
        # The given job file is run in place, as its relative paths resolve against its location
        cp "$JOB_FILE" "$OUTPUT_DIR/job.yml"
    fi
    [ "$RUNNER" = "toil" ] && mkdir -p "$LOG_DIR"
    if $PROFILE; then
        # The results of a profile run are written to a temporary directory and dropped
        RESULT_DIR="$(mktemp -d "$TMPDIR/sympolis-results.XXXXXX")" || exit 1
    fi

    echo "Running workflow with the following parameters:"
    cat "$JOB_FILE"
    run_workflow
    STATUS=$?
    if [ "$RUNNER" = "toil" ]; then
        echo "Job logs are located in $LOG_DIR"
    else
        echo "Job logs are located in $OUTPUT_DIR/trace.logs, named by the job records of $OUTPUT_DIR/trace.jsonl"
    fi
    if [ $STATUS -eq 0 ]; then
        if $PROFILE; then
            echo "Workflow execution complete. The results of the profile run were dropped"
        else
            echo "Workflow execution complete. Output files are located in $OUTPUT_DIR"
        fi
    fi
    exit $STATUS
}

main "$@"
