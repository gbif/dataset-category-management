This is a pilot project filling the category field in the registry of GBIF datasets with the appropriate `DatasetCategory` vocabulary.  

https://registry.gbif.org/vocabulary/DatasetCategory

## Candidate generation  

Each candidate dataset is gathered using dataset search from one of the terms in the category configs. For each of the terms in `searchQuery:` a **dataset search** is performed to gather candidate datasets.

https://github.com/gbif/dataset-category-management/tree/main/category-configs

After the GBIF search, candidates for all categories must have at least one
configured search term in their title or description, matched case-insensitively
as a complete term. Adjacent letters, numbers, or underscores prevent a match;
punctuation and start/end of text are allowed. For example, `lter` matches
`(LTER)` or `LTER,`, but not `alter`. Terms containing spaces are literal phrases,
and regex punctuation in terms is treated literally.

This filter no longer expands intentional stems: `metabarcod` does not match
`metabarcoding`, and `phytosociolog` does not match `phytosociological`.
Publisher-derived candidates without a search query are still kept.
Previously checked/logged datasets are not reprocessed automatically, and the
historical search-term analysis is unchanged.

Run the local matcher checks with `Rscript R/get_candidates.test.R`.

First, the workflow looks for existing issues and does not create duplicate issues for the same dataset and category combination. If no issue exists for a candidate dataset and category combination, a new issue will be created.

## Editing yaml configs

Within the `category-configs` folder, each yaml file represents a search configuration for a specific `DatasetCategory`.

The files list the search terms and other patterns used to generate candidate datasets for that category. 

### Handling with generated issues 

> Do not create issues manually. Allow github actions to create the issues. 

Each candidate dataset will get one issue per category. When an issue is **closed**, it is considered to **not** be in that category. When an issue is labeled with `add-category`, it is considered to be in that category. After which the `add-category` label is added, GitHub actions will automatically insert in the registry the category specified in the category config. The issue will also be closed automatically. So **do not** close the issue manually after adding the `add-category` label. Only close issues manually if you want to indicate that the dataset does not belong to that category.

If you want to automatically label issues with a certain label, you add that label to `yaml` config under `autoLabel`. Each time GitHub actions runs, it add the `add-category` labels specified in `autoLabel` to all open issues. 

## supported categories

Currently we support the following categories:

* eDNA
* CitizenScience
* Gridded
* Tracking
* SurveyAndMonitoring

The `SurveyAndMonitoring` configuration uses the reviewed search terms, excluding
`mycolog`, `lichenolog`, and the standalone term `count`. More specific phrases
such as `bird count` remain included. Plazi-published datasets are excluded.
Automatic labeling is disabled for this
category; generated candidates require review.

We are also expected to support the following categories in the future:

* BusinessSector 






