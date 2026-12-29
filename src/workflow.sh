#!/bin/bash
# Note: shebang not really used cause every .sh script is executes with "bash ./script.sh"

# Annotate species point data with environmental data

# TODO: determine best way to set wd and if it should be repo head or src/anno or if should
# move anno config to repo head & combine with overall wf config

cd /app/src
source /opt/conda/etc/profile.d/conda.sh
export conda_env=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['conda_env'])")
conda activate $conda_env

# authenticate gcloud service account
export sak=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['key_file'])")
gcloud auth activate-service-account --key-file=$(echo $sak)
export project=$(python3 -c "import json; print(json.load(open('config.json'))['gcp']['project'])")
gcloud config set project $project

# authenticate ee (the name of this variable MUST be exactly this, ee checks for this variable)
export GOOGLE_APPLICATION_CREDENTIALS=$(echo $sak)

export wd=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['wd'])")
export db=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['db'])")
export table=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['table'])")
export genera_path=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['genera_path'])")

sql="SELECT DISTINCT genus
    FROM $table"

# for only running one genus:
# echo "Lynx" > $genera_path
sqlite3 $db "$sql;" > $genera_path
sleep 10

# read in the assets subfolder from txt file stored locally
export geePtsP=$(python3 -c "
import json
with open('config.json', 'r') as f:
    config = json.load(f)
with open(config['gee']['assets_folder'], 'r') as f:
    print(f.read().strip())
")

# -- LOCAL DIRS --
# folder that holds CSV files to be ingested into GEE
export csvP=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['csvP'])")
# folder that holds the annotated CSV files after GEE step is complete
export annoP=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['annoP'])")

# -- GCS & GEE DIRS --
# geePtsP=project/covid-mvmnt/assets/tracks #folder holding the gee point datasets
export gcsBucket=$(python3 -c "import json; print(json.load(open('config.json'))['gcp']['bucket'])")
# dir for CSVs in GCS that will be imported GEE
export gcsInP=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['input_dir'])")
# output folder for annotated CSVs (excluding bucket name) in GCS
export gcsOutP=$(python3 -c "import json; print(json.load(open('config.json'))['paths']['output_dir'])")

# -- GEE URLs --
export gcsInURL=gs://${gcsBucket}/${gcsInP} #This is the url to the gee ingest folder
export gcsOutURL=gs://${gcsBucket}/${gcsOutP} #This is the url to the output folder (includes bucket)

# number of points in each annotation task
export groupSize=$(python3 -c "import json; print(json.load(open('config.json'))['gee']['groupSize'])")

# send csv files to GCS & GEE ingest_GEE dir
bash ./gee_ingest.sh $geePtsP $gcsInURL $csvP $groupSize

# check for running or queued ingest tasks at an interval, units = seconds
checkInterval=600
while [ $(earthengine --service_account_file="$sak" task list | grep -e "RUNNING" -e "READY" | wc -l) -gt 0 ]; do
    echo "Tasks still running or queued at $(date)"
    sleep $checkInterval
done
echo "All tasks complete for gee_ingest.sh. Executing annotation."

# generate annotations in GEE
chmod +x gee_anno.py
bash ./anno_gee.sh $geePtsP $gcsOutP 

# check for running or queued annotation tasks
checkInterval=3600
while [ $(earthengine --service_account_file="$sak" task list | grep -e "RUNNING" -e "READY" | wc -l) -gt 0 ]; do
    echo "Tasks still running or queued at $(date)"
    sleep $checkInterval
done
echo "All tasks complete for annotation. Downloading annotations to database."

# usage: has_col table column
has_col() {
    [ "$(sqlite3 "$db" "SELECT COUNT(*) FROM pragma_table_info('$1') WHERE name = '$2';")" -gt 0 ]
}

# one time execution for these 4 column deletion to clear the columns after some test runs
# before we do the full run's anno pull:
if has_col $table temp_lt_max_avg; then
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN temp_lt_max_avg;"
fi

if has_col $table temp_lt_min_avg; then
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN temp_lt_min_avg;"
fi

if has_col $table temp_lt_min_sd; then
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN temp_lt_min_sd;"
fi

if has_col $table temp_lt_max_sd; then
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN temp_lt_max_sd;"
fi

# use the config to define the env columns to create prior to importing the annotations
mapfile -t cols < <(python3 -c '
import json
for c in json.load(open("config.json"))["gee"]["collections"]:
    if c.get("run") == 1:
        print(c["colname"])
')

if (( ${#cols[@]} == 0 )); then
    echo "Error: no enabled collections found in config.json" >&2
    exit 1
fi

for col in "${cols[@]}"; do
    sqlite3 "$db" "ALTER TABLE $table ADD COLUMN \"$col\" REAL;"
done

# populate the database table with the annotations
bash ./import_anno.sh $gcsOutURL $annoP $db $table

# If the event table was written with death centroids included, 
# split them from the events and add as separate table.
# Note that final event death_dates & final event datetimes per ind are stored in animal metadata table
if has_col $table is_death_centroid; then
    sqlite3 "$db" "CREATE TABLE death_centroids AS SELECT * FROM $table WHERE is_death_centroid = 1;"
    sqlite3 "$db" "DELETE FROM $table WHERE is_death_centroid = 1;"
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN is_death_centroid;"
fi

# the only rows in event table at the time of writing the db that 
# have a value for death_date are death centroids
if has_col $table death_date; then
    sqlite3 "$db" "ALTER TABLE $table DROP COLUMN death_date;"
fi

if has_col death_centroids time_to_death; then
    sqlite3 "$db" "ALTER TABLE death_centroids DROP COLUMN time_to_death;"
fi

if has_col death_centroids timestamp; then
    sqlite3 "$db" "ALTER TABLE death_centroids RENAME COLUMN timestamp TO datetime;"
fi
