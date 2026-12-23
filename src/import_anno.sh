#!/bin/bash

# Downloads annotated data from GCS and imports into local database

# if a /r follows the args (which can be a relic of OS)
# then remove it (works in both zsh and bash)
gcsOutURL=${1%$'\r'}
annoP=${2%$'\r'}
db=${3%$'\r'}
table=${4%$'\r'}

echo gcsOutURL: $gcsOutURL
echo annoP: $annoP
echo db: $db
echo table: $table

# Set default for if should remove tmp files after download from GCS 
[[ -z "$clean" ]] && clean="true"

endTx=commit
#endTx=rollback # for testing
		
mkdir -p $annoP

# Load variables from config and genera file that was 
# created by workflow.sh based on contents of DB

export genus=($(python3 -c "
with open('$genera_path', 'r') as f:
    lines = [line.strip() for line in f.readlines()]
print(' '.join(lines))
"))

echo ${genus[@]}

envs=($(python3 -c "
import json
with open('config.json') as f:
    collections = json.load(f)['gee']['collections']
names = [item['name'] for item in collections if item['run'] == 1]
print(' '.join(names))
"))

echo $envs[@]

colnames=($(python3 -c "
import json
with open('config.json') as f:
    collections = json.load(f)['gee']['collections']
colnames = [item['colname'] for item in collections if item['run'] == 1]
print(' '.join(colnames))
"))

echo $colnames[@]


for gen in "${genus[@]}"
do
	echo "*******"
	echo "Start processing genus ${gen}"
	echo "*******"
	
	# get length of an array
  n=${#envs[@]}

  # loop to read all values and indexes
  for (( i=0; i<${n}; i++ ));
  do

    echo "Importing ${colnames[$i]}"
    
		annoN=${gen}_${colnames[$i]}
		annoPF=$annoP/${annoN}.csv
		gcsCSV=$gcsOutURL/${annoN}/${annoN}.csv

		# It seems zsh attemps to expand the * before sending to gcloud.
		# Wrap this in quotes so that shell will not expand it
		gcloud storage ls "$gcsOutURL/${annoN}/${annoN}_*.csv"

		return_value=$? # returns 0 if files exist, 1 if there are no results

		if [ $return_value = 1 ]; then
			echo "$gcsCSV does not exist. Skipping."
			continue
		fi
		
		echo "Downloading $gcsOutURL/${annoN}/${annoN}_*.csv ..."
		
		gcloud storage cp "$gcsOutURL/${annoN}/${annoN}_*.csv" "$annoP"

    echo "Merging individual task files..."
    awk '(NR == 1) || (FNR > 1)' $annoP/${annoN}_*.csv > $annoPF
    
		echo Updating the database...
		# Note that .import loads empty fields in csv as "", not NULL
		# So need to explicitly set these as null after loading
		
    #annoying but syntax highlighting does not like the set syntax
		
		echo Transaction will $endTx

		# attribute names from the CSV header
		IFS=, read -r -a headers < <(head -n1 "$annoPF" | tr -d '"\r')

		sets=""
		nulls=""
		for h in "${headers[@]}"; do
			[[ ${h,,} == anno_id ]] && continue

			# add the column to the main table if it's missing
			exists=$(sqlite3 "$db" "SELECT COUNT(*) FROM pragma_table_info('$table') WHERE lower(name) = lower('$h');")
			(( exists )) || sqlite3 "$db" "ALTER TABLE $table ADD COLUMN \"$h\" REAL;"

			sets+="${sets:+, }\"$h\" = t.\"$h\""
			nulls+="UPDATE $table SET \"$h\" = NULL WHERE \"$h\" = '';"$'\n'
		done

		[[ -n $sets ]] || { echo "Error: no data columns in $annoPF" >&2; exit 1; }

		# TODO: it is safer to set "" to null in temp table
		#   This is because any function applied to the value might return 0 for ""
		# Below it is very important for <<-EOF to have tabs instead of spaces for indentation
		sqlite3 -bail "$db" <<-EOF
			BEGIN;
			DROP TABLE IF EXISTS temp_annotated;
			.mode csv
			.import "$annoPF" temp_annotated

			UPDATE $table SET $sets
			FROM temp_annotated t
			WHERE t.anno_id = $table.event_id;

			$nulls
			DROP TABLE temp_annotated;
			COMMIT;
		EOF
    
		# Cleanup
		
    if [ $clean = "true" ]; then
      echo "Deleting temporary csv files."
      rm -f $annoP/${annoN}_*.csv
  		rm -f $annoPF
  	else
  	  echo "Did not delete intermediate csv files."
  	fi

		echo ${colnames[$i]} complete

	done
done

echo "Script complete"
