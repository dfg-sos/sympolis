cwlVersion: v1.2
class: ExpressionTool
$namespaces:
  eo: "https://dfg-sos.github.io/ontologies/eo-formats#"
$schemas:
  - https://dfg-sos.github.io/ontologies/releases/eo-formats/2.0.0/eo-formats.owl
requirements:
  - class: SchemaDefRequirement
    types: 
    - $import: GraphConstructionWorkload.yaml
inputs:
    vectorFiles: 
        type: File[]
        format: eo:GeoPackage
        eo:geometryType: "Polygon"
    filenamePrefix: string?
outputs: 
    graph_construction_workload:
      type: GraphConstructionWorkload.yaml#GraphConstructionWorkload[]
expression: | 
    ${
    class Coordinate{
        constructor(x,y){
            this.x = x;
            this.y = y;
        }
        infinityDistance(other) {
            return Math.max(Math.abs(this.x-other.x),Math.abs(this.y-other.y));
        }

        toString() {
            return this.x+","+this.y;
        }
    };

    function stringToCoordinate(coordinateString){
        return new Coordinate(...coordinateString.split(",").map(Number));
    }

    function shapefileObjectToCoordinate(filename,prefix){
        const regex = new RegExp(`${prefix}_(\\d+)_(\\d+)_.*`);
        const match = filename.match(regex);
        if (match) {
            return new Coordinate(parseInt(match[1]), parseInt(match[2]));
        }
        throw new Error("Could not parse grid coordinates from filename \""+filename+"\" with prefix \""+prefix+"\"");
    }
    function neighbouringVectorFiles(vectorFiles, prefix){
        const shapefileCoordinateMap = {};
        vectorFiles.forEach(s => {
            const nameroot = s.nameroot;
            const coordinate = shapefileObjectToCoordinate(nameroot,prefix);
            shapefileCoordinateMap[coordinate] = s;
        });
        return Object.keys(shapefileCoordinateMap).map(coordinate => {
            const primaryInput = shapefileCoordinateMap[coordinate];
            const currentCoordinate = stringToCoordinate(coordinate);
            const additionalInput = Object.keys(shapefileCoordinateMap).filter(other => {
                const distance = stringToCoordinate(other).infinityDistance(currentCoordinate);
                return distance > 0 && distance <=1;
            }).map(c => shapefileCoordinateMap[c]);
            if(additionalInput.length == 0){
                return {
                    "primaryInput":primaryInput,
                    "additionalInput":null
                };
            }
            else return {
                "primaryInput":primaryInput,
                "additionalInput":additionalInput
            };
        });
    }
    // TODO make it work even when no prefix is given
    const result = neighbouringVectorFiles(inputs.vectorFiles,inputs.filenamePrefix);
    return {"graph_construction_workload":result};
    }