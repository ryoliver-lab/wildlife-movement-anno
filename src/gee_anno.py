#!/usr/bin/env python3

# Annotate movement data with environmental layers via GEE, 
# Initiate task to send annotations paired with event_id as CVS files to GCS

import ee
import os
import json
import sys
import glob
import time
import datetime

# for testing: define variables here that would be normally
# defined by args passed with calling this script in workflow.sh
# meaning do not run the chunk after that uses sys.arg if using 
# this chunk instead
# os.chdir('src/anno')
#_datP = "projects/covid-mvmnt-2024-440720/assets/mortality/Sus"
#_outP = "annotated_sample/Sus_temp_lt_max_avg"
#_gen = "Sus"
#_env_id = "projects/covid-mvmnt-2024-440720/assets/temp_max_DOY_1950_1980"
#_col_name = "temp_lt_max_avg"
#_band = "temp_lt_max_avg"

# store args as variables, starting at 1 index because 0 index is script name
_datP = sys.argv[1]
_outP = sys.argv[2]
_gen = sys.argv[3]
_env_id = sys.argv[4]
_col_name = sys.argv[5]
_band = sys.argv[6]

t0 = time.time()

# load config
config_path = '/app/src/config.json'
with open(config_path, 'r') as f:
    config = json.load(f)
    
# read text file for service account
with open(config['gcp']['service_account'], 'r') as f:
    sa_email = f.read().strip()

# extract variables from config
wd = config['paths']['wd']
input_dir = config['paths']['input_dir'] 
output_dir = config['paths']['output_dir']
_bucket = config['gcp']['bucket']
_colImageId = config['gee']['_colImageId']
_colMillis = config['gee']['_colMillis']
_colTimestamp = config['gee']['_colTimestamp'] 
_colTimestamp_hfp = config['gee']['_colTimestamp_hfp']

# function to extract pixel values from a specific band of a collection
def select_band(img):
  img = ee.Image(img).select([_band])
  
  # do not include temp_lt_avg or temp_lt_sd here bc these are Images so select_band is not called for it
  if _col_name == "elev":
     fc = ptsGrp
  else:
    fc = ee.FeatureCollection(ee.List(img.get('features')))

  vals = img.reduceRegions(
        #reducer = ee.Reducer.first().setOutputs([_col_name]),
        reducer = ee.Reducer.median().setOutputs([_col_name]),
        scale = img.projection().nominalScale(),
        #tileScale = 16, # inc to split up tiles more finely, reduce oom errors
        collection = fc)
  # return collection without duplicate elements
  vals = vals.set(_colImageId, img.get('system:index'))
  return vals

# function to add a attribute for timestamp in milliseconds 
# to points data
def add_milli(f):
  mil = ee.Date(f.get(_timestamp)).millis()
  f = f.set(_colMillis, mil)
  return(f)

# For WCS human impact index ImageCollection (not ml_hfp):
# function to add new property system:time_end to HFP images
# since each image represents 01/01-12-31 of each year,
# calcuate the milliseconds for 12/31 of the image's year
def add_end_prop(image):
    # retrieve indiviudal image start time (millisec)
    start_ms = ee.Number(image.get('system:time_start'))
    year = ee.Date(start_ms).get('year')
    # construct 12/31 of the same year in millisec
    end_date = ee.Date.fromYMD(year, 12, 31)
    end_date_ms = end_date.millis()
    return image.set('system:time_end', end_date_ms)

# set up service account credentials
credentials = ee.ServiceAccountCredentials(
    email = sa_email,
    key_file = config['paths']['key_file']
)
ee.Initialize(credentials)
time.sleep(10)

print(f"Processing {_datP}")

# convert point data to feature collection
pts = ee.FeatureCollection(_datP)

print(f"Setting up annotation tasks for {_col_name}")

# get GEE asset type
assetType = ee.data.getAsset(_env_id)['type']

# load GEE asset
if(assetType=='IMAGE'):
    layer = ee.Image(_env_id).select([_band])
elif (assetType=='IMAGE_COLLECTION'):
    if _col_name == "elev":
        # DEM is timeless for our purposes so combine into one layer 
        # to disregard timestamp metadata. If we treat as individual
        # images, the metadata inhibits spatial intersections under
        # the hood when point timestamps do not overlap
        layer = ee.ImageCollection(_env_id).mosaic()
    else:
        layer = ee.ImageCollection(_env_id)
else:
    sys.exit(f"Invalid asset type: {assetType}")

# define groups based on number of rows
# 'grp' is the integer groupSize assigned by the config
maxgrp = pts.aggregate_max('grp').getInfo()
groups = range(maxgrp+1) # need +1 because indexing starts at 0
if(len(groups)>1):
  print(f'Splitting annotation into {len(groups)} tasks')

# iterate each subset of points over each GEE env layer set in config
# note: groups start at 0
for group in groups:

  # for testing:
  # group = 0

  # set up service account credentials
  # (keep inside loop bc tasks can have long runtimes, so refresh each iteration)
  credentials = ee.ServiceAccountCredentials(
      email = sa_email,
      key_file = config['paths']['key_file']
  )
  ee.Initialize(credentials)
  time.sleep(10)

  ptsGrp = pts.filter(ee.Filter.eq('grp', group))
  # Make sure there are points in the group. Can result in 0 records if .group
  # does not exist in the dataset.
  assert ptsGrp.size().getInfo() > 0, "No points in group. Cannot execute annotation."

  if assetType == 'IMAGE': # examples: layer: temp_lt_avg, temp_lt_sd # TODO: remove this comment since we are not moving forward with these single image annotations & instead using ImageCollection for temp min/max avg & SD
    # Note that the band is selected above, when loading the layer
    anno = layer.reduceRegions(
      reducer = ee.Reducer.first().setOutputs([_col_name]),
      collection = ptsGrp,
      scale = layer.projection().nominalScale()
    )
  elif assetType == 'IMAGE_COLLECTION':
    # define bounding box of points
    ptsGrpBounds = ptsGrp.geometry().bounds()
    
    # reduce bounds of layer in different ways depending on if
    # collection is a mosaic or a true imageCollection
    if _col_name == "elev": # do not include temp_lt_avg or temp_lt_sd here bc these are Images not ImageCollections # TODO: remove this comment since we are not moving forward with these single image annotations & instead using ImageCollection for temp min/max avg & SD
      layerReducedToBounds = layer.clip(ptsGrpBounds)
      # if annotating with mosaic layer, execute similar reduceRegions operation
      # as done for single image, but adjusted for mosaic
      anno = select_band(layerReducedToBounds)

    else:
      # if annotating layer WCS HFP, use _colTimestamp_hfp, otherwise normal timestamp
      if _col_name == "hfp":
        _timestamp = _colTimestamp_hfp
      else:
        _timestamp = _colTimestamp
      
      ptsGrp = ptsGrp.map(add_milli)

      # If processing hourly layers, which we only do for concurrent temp and precip,
      # reduce the amount of images compared to each location by filtering to only hourly 
      # images 2 hours (7,200,000 milliseconds) prior to min time_start and 2 hours after the max 
      # time_end of the chunk of event points. Could use 1 hour but using safer buffer.
      # Note that we do NOT do this for ImageCollections with coarser (like annual) temporal res
      # bc it filters out images that do need to be compared to the events, and those tasks 
      # are already fast so no need to reduce amount of images compared.
      if _col_name in ("temp", "precip"):
        min_ms = ee.Number(ptsGrp.aggregate_min(_colMillis)).subtract(7200000)
        max_ms = ee.Number(ptsGrp.aggregate_max(_colMillis)).add(7200000)
        layerReducedToBounds = layer.filterBounds(ptsGrpBounds).filterDate(min_ms, max_ms)
      else:
        layerReducedToBounds = layer.filterBounds(ptsGrpBounds)

      if _col_name == "hfp":
        # add property for time_end
        # no need to add the filter for the min_ms & max_ms cause there are only ~20 annual
        # images so this layer is already fast
        layerReducedToBounds = layerReducedToBounds.map(add_end_prop)

      if _col_name in ("temp_lt_max_avg", "temp_lt_min_avg"):
        # for temp min/max long-term avg and SD, the temporal filter needs to include bands within
        # 1 week prior to DOY through 1 week after DOY for all years 1950-1980 
        reducer = ee.Reducer.mean().combine(ee.Reducer.stdDev(),
                                           # pass same input to both functions for mean & stdDev 
                                            sharedInputs = True)

        # define function that will be iterated over each point in the group
        def add_stats(point,
              proj = layerReducedToBounds.first().projection(),
              reducer = reducer):

            date = ee.Date(point.get(_colMillis))

            # band names for the 15 days centered on the point
            names = ee.List.sequence(-7, 7).map(lambda i: ee.String('DOY_').cat(
                date.advance(i, 'day').getRelative('day', 'year').add(1).format('%d')))

            def window_stats(image, reducer = reducer):
                window = image.select(image.bandNames().filter(ee.Filter.inList('item', names)))
                return window.reduce(reducer)  # bands: mean, stdDev

            # rename bands based on _col_name
            if _col_name == "temp_lt_max_avg":
                new_names = ['temp_lt_max_avg', 'temp_lt_max_sd']
            elif _col_name == "temp_lt_min_avg":
                new_names = ['temp_lt_min_avg', 'temp_lt_min_sd']
            else:
                new_names = ['mean', 'stdDev']  # fallback: keep default names

            stats = (layerReducedToBounds.map(window_stats).mean()
                    .select(['mean', 'stdDev'], new_names)
                    .reduceRegion(reducer = ee.Reducer.first(),
                                  geometry = point.geometry(),
                                  crs = proj))

            return point.set(stats)

        # the output anno is a featureCollection, just like the alternative annotation path for regular 
        # ImageCollection layers
        # but this wraps 2 layers: mean and stdDev, so appending 2 columns to all points in the group
        anno = ptsGrp.map(add_stats)
        #test = pd.DataFrame([f['properties'] for f in anno.getInfo()['features']])

      # for all other ImageCollection layers that are not the long-term temp min/max avg or SD...
      else: 
        # Define a filter operation to keep only the ImageCollection images with 
        # temporal ranges that include the timestamp of the points.
        filter = ee.Filter.And(
                  ee.Filter.lessThanOrEquals(leftField = 'system:time_start',
                                              rightField = _colMillis),
                  ee.Filter.greaterThan(leftField = 'system:time_end',
                                        rightField = _colMillis))
        
        # apply the temporal filter to output a feature collection where each point
        # has a new property called "features" that contains a list of all images that
        # match temporally.
        joined = ee.Join.saveAll('features').apply(layerReducedToBounds, ptsGrp, filter)
        #print(joined.size().getInfo())

        # assert that the size of joined is > 0
        #assert joined.size().getInfo() > 0, "Data after filtering is of size 0"
        
        anno = joined.map(select_band).flatten()

  # if the asset type is neither IMAGE nor IMAGE_COLLECTION...
  else:
    sys.exit(f"Invalid asset type: {assetType}")
  
  # sort by event ID and remove rows with NULL values
  # note: these will still show up in the DB as NA (since the join later with the existing 
  # event table will not include these event IDs) but may as well not save these rows to CSV...
  anno = anno.sort('anno_id').filter(ee.Filter.notNull([_col_name]))
  # test = pd.DataFrame([f['properties'] for f in anno.getInfo()['features']])

  # remove negative erroneous values (0's are retained)
  if _col_name != "ndvi":
    anno = anno.filter(ee.Filter.gte(_col_name, 0))
  
  fileN = f'{_gen}_{_col_name}_{group}'

  # define the columns to retain, giving special attention to retain 
  # the stdev col if doing the long-term temp min/max avg annotation
  selectors = ['anno_id', _col_name]
  if _col_name in ('temp_lt_max_avg', 'temp_lt_min_avg'):
      sd_col = _col_name.replace('_avg', '_sd')
      selectors.append(sd_col)

  task = ee.batch.Export.table.toCloudStorage(
          collection = anno,
          description = fileN,
          bucket = _bucket,
          fileNamePrefix = os.path.join(_outP, fileN),
          fileFormat = 'csv',
          selectors = selectors
          )
  
  print("Starting task")
  task.start()
  
  print(f'Task for group {group} started')
  print(f'Results will be saved to gs://{_bucket}/{_outP}/{fileN}.csv')

print(f"Script completed in {time.time() - t0} seconds")
