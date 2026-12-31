# Environmental Annotation for Wildlife Movement Databases via Google Earth Engine

Annotate wildlife movement tracks with environmental layers from Google Earth Engine using a built Docker image. 

Order of operations orchestrated by `workflow.sh`:

1. `gee_ingest.sh` - sends local data to bucket
2. `anno_gee.sh` - iterates each combination of input point data & GEE annotation layers
3. `gee_anno.py` - executes annotation via GEE
4. `import_anno.sh` - pulls annotations into local database

# Steps

### GEE Project Setup

**1. Create a Google Cloud project in the console**

  - Optional: see [Google's documentation](https://docs.cloud.google.com/resource-manager/docs/creating-managing-projects)
  - Navigate to the [console resource manager page](https://console.cloud.google.com/cloud-resource-manager?start_index=1&walkthrough_id=resource-manager--create-project) and select Create Project 
  - Under Organization select `ucsb.edu` or your own institution
  
**2. Create a Google Cloud Console billing account**

  - Optional: see [Google's documentation](https://docs.cloud.google.com/billing/docs/how-to/create-billing-account)
  - Navigate [here](https://console.cloud.google.com/billing) and select Create Account
    - If your organization allows you to create an institutional or business account to link with your project, select that option, otherwise create a personal billing account but some organizations may have restrictions on linkng personal billing accounts to institutional projects. At UCSB you can request a purchase order within your department to establish an institutional billing account.
    - Note: the account will not be charged as long as you stay within your free storage and compute limits
  - Recommended: Set up a ~$10 [budget alert](https://docs.cloud.google.com/billing/docs/how-to/create-billing-account#set-up-budgets) to track your spending
  
**3. Create a service account associated with your new project**

  - If prompted to create a name for your service account, you can choose something like your project name followed by `-sa`. This will be the string used for your service account email, ex: `my-project-sa@my-project.im.gserviceaccount.com` that is an identifier used to authenticate yourself in in the workflow.
  - While this service account string is not explicitly dangerous to expose, it is recommended to avoid publishing any personal account information on GitHub or otherwise, which is why the workflow is set up to read this string from a text file mounted on the container.

**4. Add a service account key**

  - This can be done in the command line, as described in Google's documentation, but it is simpler to do in the browser.
  - In the [Google Cloud Console](https://console.cloud.google.com), navigate to the Service Accounts tab in the left panel, then click the email for the service account. Select the Keys tab or the three vertcial dots on the right and select "Add key" and download the json file. See [Google's documentation](https://cloud.google.com/iam/docs/keys-create-delete#creating). This key allows for authentication within scripts without user input and should be stored somewhere safe on your machine. 
  
**5. Add permission to access project's assets**

 - Assets are the intermediate form of the input data, essentially converting the data you uploaded to your bucket into a readable format for the annotation step. So if you upload new data to your bucket, the assets will also need to be updated. While the console can be helpful for viewing, deleting, and uploading assets manually if you are logged into your project in the browser, the workflow does the upload programmatically so you need to set permissions in advance.
 - In the console, navigate to the Service Account tab in the left panel and click the email for the service account. Select the Permissions tab, then select Manage Access. Add a role for `Earth Engine Resource Admin`
 - If your account requires more permissions, you can always return here later to add them. Errors occur if permissions are not in place, such as claims that a file in your bucket is not readable. There are tons of permissions and their meanings are confusing, so Googling the situation is the best solution in these cases. I have found that adding a few extra permissions is not harmful, but be careful to not make everything public.
 
**6.  Create a bucket in [Google Cloud Storage](https://console.cloud.google.com/storage) linked to the billing account** 
  - As noted above in step 2: When prompted to link your billing account, you may be restricted from using a personal account if your project is registered under UCSB or other institution.
  - In your bucket, create two subdirectories, one for storing GPS data pre-annotation, and the other for storing the annotated GPS data. The names don't matter as long as you correctly enter them in the config.
  - Add roles for your bucket: On the homepage for your bucket, navigate to the Permissions tab and select Grant Access. Enter your service account email in the box labeled "New principals" and assign the following four roles: `Storage Admin`, `Storage Object Admin`, `Storage Object Creator`, `Storage Object Viewer`
  - Note on billing: charges will incur if you store a large amount of data in your bucket. It is recommended to delete old ingested and annotated CSVs immediately after they have been imported into the database. There is an option to set up a soft delete policy.

### Config

Modify the config as necessary, such as the name of your database, environmental layers, bands, and bucket subdirectories.

### Database

Ensure input database meets the following requirements:

- GPS table that can be called anything but by default is called "event" (if different, specify in config)
- latitude and longitude are in degrees and called `lat` and `lon`
- timestamps are all in consistent format "%Y-%m-%d %H:%M:%S" and attribute is called `timestamp`
  - HH:MM:SS is not necessary to include, but if timestamps lack the time component then they will be appended with 00:00:00
- event table may contain boolean attributes `death_date` and `is_death_centroid` (all values to F if you did not specifically calcuate death centroids as we do in the `mortality-db` repo), but this attribute is not required. For events (not death centroids) the death date is stored in the animal metadata table
- datetime attribute `anno_hfp_datetime` used for HII layer (see table) in the same format as `timestamp` but with correct year of event and day and month being January 1, and time should be the correct time of the event
- attribute `event_id` which is flexible but by default is a random numeric ID composed of enough digits for each value to be unique
- character column `genus` (used for separating many points into chunks to submit to GEE)

### Build Docker image

It is necessary to rebuild the image anytime you modify files in the container.

```
docker build -t anno-wf:latest .
```

### Run container

- run the container with the following command, mounting the input data, modified config, key file, text file that includes the service account name, and assets filepath.
  - `--rm` = remove container afterwards
  - `:ro` = read only
  
```
docker run -it --rm \
    -v /path/wildlife-movement-anno/data:/app/data \
    -v /path/wildlife-movement-anno/src/config.json:/app/src/config.json:ro \
    -v /path/key-file.json:/app/key-file.json:ro \
    -v /path/gee_sa.txt:/app/gee_sa.txt:ro \
    -v /path/gee_af.txt:/app/gee_af.txt:ro \
    anno-wf:latest > ./anno_output.txt 2>&1
```

To run the container with Apptainer:

- push the built Docker image to DockerHub with `docker login` then `docker push username/wildlife-movement-anno:latest`
- `module load apptainer`
- Pull the `.sif` file with `apptainer pull --docker-login {workflow}.sif docker://username/wildlife-movement-anno:latest`
- Unpack the file with `apptainer build --sandbox ./{workflow}_sandbox/ ./{workflow}.sif`
  - Note that on HPC, unpacking may only be executed on the login nodes. This step may take several minutes.
- launch the container with `apptainer exec` replacing docker run in the chunk above

### System Requirements

These have already been installed in the built Docker image:

- `miniconda3`
- `earthengine-api`
  - `conda install -c conda-forge earthengine-api`
  - version 1.6.0
- `google-cloud-sdk`
  - version:
  ```bash
  Google Cloud SDK 532.0.0
  bq 2.1.21
  core 2025.07.25
  gcloud-crc32c 1.0.0
  gsutil 5.35
  ```

### Resources

- [Google Cloud Console](https://console.cloud.google.com)
- [Google Cloud Storage](https://console.cloud.google.com/storage)
- Monitor your project's mothly usage of Earth Engine Compute Units [here](https://console.cloud.google.com/apis/api/earthengine.googleapis.com/quotas). The table helpfully shows % used and updates in real time as tasks run. The % used refreshes to 0 on the 1st of each month. It is recommended to [set up a usage alert](https://console.cloud.google.com/monitoring/alerting/policies/create) so that at a certain percentage of EECU usage triggers a notification.
- Monitor your tasks with the [task manager](https://code.earthengine.google.com/tasks). Details about this can be found in this [issue comment](https://github.com/ryoliver-lab/wildlife-movement-anno/issues/9#issuecomment-5895846707). Each task in the task manager tool also shows how many units were used. If a task retries multiple times (which is sometimes due to large memory load) the task will use more units. If a task fails, check the error here. Use the bulk cancel feature if the tasks are failing regularly but many have already been submitted for that run.

### Environmental Layers Metadata

env ID | band ID | col_name | details
-- | -- | -- | --
[ECMWF/ERA5_LAND/HOURLY](https://developers.google.com/earth-engine/datasets/catalog/ECMWF_ERA5_DAILY) | temperature_2m | temp | units = Kelvin, pixel size = 11,132 meters
[MODIS/MOD09GA_006_NDVI](https://developers.google.com/earth-engine/datasets/catalog/MODIS_MOD09GA_006_NDVI) | NDVI | ndvi | pixel size = 463.313 meters
[COPERNICUS/DEM/GLO30_2024_1](https://developers.google.com/earth-engine/datasets/catalog/COPERNICUS_DEM_GLO30) | DEM | elev | digital elevation model, units = meters above sea level, resolution = 30 meters, split up into tiles spatially. This dataset is timeless for our purposes, but has underlying timestamp metadata per individual image that is interpretable and filtered under the hood by default. Therefore this dataset must be mosaic'd for processing to ignore time. Filter out negative values after annotation.
[ECMWF/ERA5_LAND/HOURLY](https://developers.google.com/earth-engine/datasets/catalog/ECMWF_ERA5_DAILY) | total_precipitation_hourly | precip | units = meters, pixel size = 11,132 meters
`projects/HII/v1/hii` | human_impact_index | hfp | Custom collection created by [Wildlife Convervation Society](https://www.wcs.org/), see GEE layers displayed [here](https://code.earthengine.google.com/f904097220e577cad2e0dc5379371c91) and data descriptions: [GEE data access](https://www.wcshumanfootprint.org/data-access); [description of mapping human impacts](https://wcshumanfootprint.org/). Resolution = 300m. One image per year 2001-2020 that encompasses January 1 - December 31. But because the timestamps are specifically for the single day 1/1/YYYY and have no inherent end date for 12/31, we must both create a specific timestamp attribute in the event data for this layer and add the property for time end to the image collection.
`projects/covid-mvmnt-2024-440720/assets/ml_hfp_cogs` | mlHFI_prediction | ml_hfp | [A machine-learning approach to human footprint index estimation with applications to sustainable development](https://iopscience.iop.org/article/10.1088/1748-9326/abe00a). Resolution = 300m, spans 1999 - 2024, most receltnly updated in 2026. Custom collection created by the Oliver Lab. Converted annual rasters into COGs. See closed [issue](https://github.com/ryoliver-lab/mortality-db/issues/83) for processing details and [qmd](https://github.com/ryoliver-lab/mortality-db/blob/main/code/dev/ml_HFP/ml_HFP.qmd) for comparison to other HFP dataset. 
`projects/covid-mvmnt-2024-440720/assets/temp_max_biweekly_1950_1980` | all | temp_lt_max_avg | Custom Image created by the Oliver Lab created from the ERA5 hourly dataset. This image has 760 bands that each represent 1 DOY and a summary metric for temperature. The first 365 bands are the mean max temperature and the second 365 bands are the standard deviation of the temperature window. These were generated by first calculating the daily maximum of each DOY between 1950-1980. Then 15-day windows were applied to each DOY in every year, including the seven days prior & after the DOY. Across each respective window throughout the 31 years, the average max temperature and standard deviation was calculated for that window and saved within a single band in this Image. When this layer is annotated, only include this average layer in the config and the paired standard deviation attribute called temp_lt_max_sd will also be pulled into the database. For scripts for how these were generated, contact repo owners as they are stored in a separate repository.
`projects/covid-mvmnt-2024-440720/assets/temp_min_biweekly_1950_1980` | all | temp_lt_min_avg | Custom Image created by the Oliver Lab created from the ERA5 hourly dataset. This image has 760 bands that each represent 1 DOY and a summary metric for temperature. The first 365 bands are the mean min temperature and the second 365 bands are the standard deviation of the temperature window. These were generated by first calculating the daily minimum of each DOY between 1950-1980. Then 15-day windows were applied to each DOY in every year, including the seven days prior & after the DOY. Across each respective window throughout the 31 years, the average min temperature and standard deviation was calculated for that window and saved within a single band in this Image. When this layer is annotated, only include this average layer in the config and the paired standard deviation attribute called temp_lt_min_sd will also be pulled into the database. For scripts for how these were generated, contact repo owners as they are stored in a separate repository.

### Notes

- At the end of `workflow.sh` after all the annotation has completed and been merged into the event table, there are a few SQLite commands that do some housekeeping for attributes that are specific to our mortality workflow. If the columns referenced are not present, such as `time_to_death`, these commands will not error. 

- If annotating with custom layers `temp_max_lt_avg` or `temp_min_lt_avg`, the value for band in the config must be `all` because we must retain all 760 bands of the custom `Image` asset.

- Running the workflow locally requires enough space on your machine to download the CSVs just before they are integrated into the database. If there is not ample storage available then the workflow will error on `import_anno.sh`, and you will have to pick it up again here when you have cleared space.

- If large tasks are submitted or many are queued and then cancelled in the task manager in the browser, they may appear to have been cancelled but remain pending or active on the backend. Use `earthengine` in the command line such as `earthengine task cancel all` or `earthengine task cancel {TASK-ID}`. You can first run `earthengine task list` to see which are still problematic on the backend. When running `earthengine` commands, you can point to your local service account key with  `--service_account_file` to automatically authenticate. Example of a command to check the most recent 10 tasks: `earthengine --service_account_file /path/to/key-file.json task list | head -n 10`

- For large annotation runs, such as those that take days with many thousands of takss that are submitted in batches, keep your machine connected to wifi or some tasks will fail to submit with an ambiguous error message. Recall that the workflow includes regular & automated authentication renewal required as tasks are submitted. 

- When developing a new approach to annotate points using python, use the javascript code editor to pull annotations for some of the points points in a different way to validate your methods. [Example](https://github.com/ryoliver-lab/mortality-db/issues/35#issuecomment-6129984374) 

- You can check assets in your project in the command line with `earthengine --service_account_file /path/to/key-file.json ls -l projects/proj_name/assets`. The maximum storage for all assets in a project is 250 GB. 

### Creating your own GEE Assets

You can upload rasters in COG format to and convert them to your own `ImageCollection` to use for annotation. The `ImageCollection` is an asset that includes the rasters themselves, which are `Image` assets. While the `ImageCollection` is not required to have properties such as temporal ranges, each `Image` asset within the collection must have temporal properties and a suitable bandname. This was done for machine learning human footprint `ImageCollection` described above. [Issue#6](https://github.com/ryoliver-lab/wildlife-movement-anno/issues/6) describes how we may make this a more common part of the annotation workflow and includes code for repeating the process.

Once an asset is created that you would like to share, you can make it public for all users or share it specifically with another service account. In the [Code Editor](https://code.earthengine.google.com/), select the share icon for the asset in the left pane.

### Future development

If we expand this docker image to use R as well to include analysis scripts, the image becomes larger with a different base. We need to use R with tidyverse and then control R package versions afterwards with `install.packages`

Please open an issue if you have an idea for how this repository could be improved. 
