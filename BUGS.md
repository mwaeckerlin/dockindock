# Bugs

## B1: The pipeline builds the image a second time

Fixed in 1.0.9. The npm script `test:config` ran `npm run build` before `tests/image-check.sh`. The reusable workflow builds the image in its step `build` and runs `npm test` afterwards, so the test step built the image once more. That build resolved the parent image again; when the parent had been published during the first build, the cache missed and the whole image was built a second time.

`npm test` no longer builds the product image. `tests/image-check.sh` builds its own private test image.

Regression: `tests/pipeline-contract.sh`, `test_reads_built_image`.
