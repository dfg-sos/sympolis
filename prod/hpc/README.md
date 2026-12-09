# HPC Deployment
The [runner script](run-sympolis.sh) installs and runs the Sympolis workflow on a HPC system with
Slurm and Apptainer. By default it runs the workflow with `toil-cwl-runner`, which submits every
workflow step as a Slurm job. The script loads the `python`, `apptainer`, `gcc` and `squashfs`
environment modules.

# Installation
Download the script from the latest release:
```shell
curl -fsSLO https://github.com/dfg-sos/sympolis/releases/latest/download/run-sympolis.sh
chmod +x run-sympolis.sh
```
A released script installs the workflow of its release and runs the image of the same version.
The script in this repository installs the `main` branch and runs the `latest` image instead.

Its first call installs the workflow and Toil into the directory of the script, so place it in a
directory of its own:

| Path | Content |
|---|---|
| `Sympolis.cwl`, `cwl/` | The workflow definition |
| `jobs/` | The presets shipped with the workflow, see [Job Files](../../README.md#job-files) |
| `input/` | The example inputs shipped with the workflow |
| `venv/` | Toil and Node.js |
| `runner-<Version>/` | sos-cwl-runner, installed on the first run with `--runner cwltool` |
| `output/` | The runs, see [Outputs](#outputs) |

`--update` reinstalls the workflow and Toil, keeping the outputs and the files you added to `jobs`
and `input`. To upgrade to a newer release, download its script into the same directory and run it
with `--update`.
```shell
./run-sympolis.sh --update
```

# Running the Workflow
A run takes the input file, a GeoPackage (`.gpkg`) or a shapefile (`.shp`), and a preset holding
every parameter, the partition depth included. Without `--preset`, [_default.yml_](../../jobs/default.yml)
is used.
```shell
./run-sympolis.sh --preset jobs/dbsc200_sweep.yml <File.gpkg>
```
The input of the preset is replaced by the given file. Alternatively, pass a complete job file with
`--job`, which is run as is, its input included. Its relative paths are resolved against the
location of the job file.
```shell
./run-sympolis.sh --job <Job.yml>
```
The script exits with the exit status of the CWL runner. To run the workflow without the script, see
its `run_toil` and `run_cwltool` functions for the options passed to the runners.

| Option | Effect |
|---|---|
| `--preset <File>` | Job file holding the parameters of the run, its input being replaced by the input file |
| `--job <File>` | Complete job file, run as is. Cannot be combined with an input file or `--preset` |
| `--profile` | Keeps the logs of every job instead of only those of failed jobs, and drops the results of the run, see [Profiling](#profiling) |
| `--local` | Runs every job on this machine instead of submitting it to Slurm, see [Running on a Single Node](#running-on-a-single-node) |
| `--runner toil\|cwltool` | Runs the workflow with `toil-cwl-runner` (default) or with [sos-cwl-runner](https://github.com/dfg-sos/file-format-aware-cwl-runner), see [Running on a Single Node](#running-on-a-single-node) |
| `--image-tag <Tag>` | Runs the workflow steps with `ghcr.io/dfg-sos/sympolis:<Tag>` instead of the image of the script's version, e.g. another release or `edge` for the latest build of `main`. The image is replaced by a cwltool override written to `<Run>/overrides.yml` |
| `--update` | Reinstalls the workflow and exits |

### Slurm Settings
Toil submits every job that is ready to Slurm and polls its state every second by default. To
spare the Slurm controller, the script limits both, and retries failed jobs with doubled memory.
Each job gets a time limit of `23:59:59`. The limits are set through environment variables:

| Variable | Default | Effect |
|---|---|---|
| `SYMPOLIS_MAX_JOBS` | `50` | Maximum number of jobs submitted to Slurm at a time |
| `SYMPOLIS_POLLING_WAIT` | `1` | Seconds between two queries of the state of the jobs |
| `SYMPOLIS_RETRY_COUNT` | `2` | Number of retries of a failed job, each doubling its memory |

```shell
SYMPOLIS_MAX_JOBS=20 SYMPOLIS_POLLING_WAIT=10 ./run-sympolis.sh <File.gpkg>
```

### Running on a Single Node
With `--local`, Toil runs every job on the machine of the script instead of submitting it to Slurm,
e.g. within a Slurm job allocating a whole node. It uses the CPUs of the Slurm allocation
(`SLURM_CPUS_ON_NODE`), or all CPUs of the machine outside of Slurm.

`--runner cwltool` runs the workflow with sos-cwl-runner, a cwltool recording a trace of the run,
which runs the jobs in parallel on this machine and therefore requires `--local`. Its pinned
release is installed into `runner-<Version>` next to the script on first use.
```shell
./run-sympolis.sh --local --runner cwltool <File.gpkg>
```

# Outputs
Every run gets its own directory `output/<Experiment>/<Run>` next to the script. The experiment is
named after the input file and the preset (`<File>_<Preset>`), or after the job file when using
`--job`. The run is named after its start time (`<YYYYmmdd-HHMMSS>`), suffixed with a counter
when several runs of the same experiment start within the same second, so runs can execute in
parallel.

| File | Content |
|---|---|
| `job.yml` | The job file of the run |
| `toil.log`, `cwltool.log` | The console output of the run, named after the runner |
| `logs/` | The logs of the failed jobs, or of every job with `--profile` (Toil) |
| `trace.jsonl`, `trace.logs/` | The trace of the run and the stdout and stderr of its jobs (`--runner cwltool`) |
| `overrides.yml` | The image override, when using `--image-tag` |
| `<File>_Sympolis.gpkg`, `<File>_Sympolis_MultiPolygons.gpkg` | The results, see [Outputs](../../README.md#outputs), unless `--profile` is given |

### Profiling
`--profile` runs the workflow to measure it rather than to obtain its results, which are written to
a temporary directory and dropped.

- **Toil** keeps the logs of every job in `logs/`. The stdout log of each job
  (`<Step>.stdout_<n>.log`) ends with a `Summary:` line in JSON, holding its parameters, inputs and
  outputs with their sizes, metrics such as feature counts, and its runtime in seconds.
- **sos-cwl-runner** writes `trace.jsonl` in every run, holding per job its step, exit code,
  runtime and peak memory, and the path of its stdout and stderr in `trace.logs/`.
