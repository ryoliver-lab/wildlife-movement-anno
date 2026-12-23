#!/bin/bash

# Overall Script Function:
# 1. evaluates the command run in workflow.sh with args for where to find the db,
#     where to output the CSV's to, and where to send them within GEE
# 2. downloads trimmed event data from the processed_data dir in this repo to local CSVs, with some processing:
#       - renames event_id to anno_id
#       - formats the time stamp
#       - creates group numbers based on groupSize because of the limitation of GEE to authenticate a certain amount of data at once
# 3. if CSV has data, it is uploaded to GCS
# 4. uploads from GCS to GEE

#eval "$(docopts -h - : "$@" <<EOF
#Usage: gee_ingest.sh [options] <argv> ...
#Options:
#      --help     Show help options.
#      --version  Print program version.
#      --db=db    Path to the mosey database.
#----
#gee_ingest.sh 0.1
#EOF
#)"

geePtsP=${1%$'\r'} # The path to the GEE folder that will hold the point assets
gcsURL=${2%$'\r'} # The path to the GCS URL folder that will hold CVSs for import to GEE
outP=${3%$'\r'} # The path to the local folder that holds CVSs for import to GCS
groupSize=${4%$'\r'} # n points

# Set default to use if DB path is not already set in config
[[ -z "$db" ]] && db=$wd/data/database/mortality.db

mkdir -p $outP # should this be "gcsOutP" instead?

# entIds=($(mlr --csv --opprint filter '$run == 1' then cut -f individual_id ctfs/$entity.csv | tail -n +2))
entIds=($(cat $genera_path))

echo "Extracted species:"
printf '%s\n' "${entIds[@]}"

n=${#entIds[@]}

echo Loading $n $entity.


# use for loop to read all values and indexes
for (( i=0; i<${n}; i++ ));
do

  entId=${entIds[$i]}
  
  echo "*******"
  echo "Start processing ($entity id: $entId)"
  echo "*******"
  
  csv=${outP}/${entId}.csv
  export csv=${outP}/${entId}.csv
  export gcsCSV=${gcsURL}/${entId}.csv
  export geePts=${geePtsP}/${entId}

  
  # Earthengine can't do annotation with tasks greater than 1e6 points
  # So need to break them up to that value at most. row_number returns 1..n. 
  # Subtract 1 so that the resulting number of groups will be correct. Since 
  # groupSize is an integer defined in the config,
  # the result will be cast to an integer (equivilant to floor() operation)
  
  # Calculates groups according to timestamp, lon, lat and also sorts the final dataset
  # (always retain timestamp first for faster processing)
  sql="select event_id as anno_id, lon, lat,
    strftime('%Y-%m-%dT%H:%M:%SZ', timestamp) as timestamp,
    strftime('%Y-%m-%dT%H:%M:%SZ', anno_hfp_datetime) as timestamp_hfp,
    	(row_number() over (order by timestamp, lon, lat)-1)/$groupSize as grp 
    from $table 
    where genus = '${entId}'
    order by timestamp, lon, lat;"
 
  echo Extracting data...
  
  /usr/bin/env sqlite3 -header -csv $db "$sql;" > $csv
  
  #Check number of rows and skip if there are none
  #If no rows, file will be empty and rows=0
  #If there are rows, file will have header so num records is rows-1
  rows=$(  cat $csv | wc -l )
  
  if [ $rows = 0 ]; then
    echo "Extracted 0 rows, skipping."
    rm -f $csv
    continue
  fi
  
  echo "Extracted $(($rows-1)) rows" # subtract the header
  
  # Upload file to GCS
  echo Uploading file to GCS...
  gcloud storage cp -r "$csv" "$gcsCSV"

  # Import file into GEE
  # --force ensures overwrite of any old asset with the same name
  echo Starting GEE import task...
  earthengine --service_account_file="$sak" upload table  --asset_id $geePts $gcsCSV --x_column lon --y_column lat --force

  # Cleanup
  rm -f $csv
done

echo "Script complete; GEE ingest job has launched."
