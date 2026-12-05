# Rabbit mesh provenance

The files under `riley_*` and `feebs_*` are verbatim coordinate and connectivity
tables from this repository's `data/rabbits/` at commit
`1e06ed65`. They retain Riley native node ordering and the original metre
units. The historical mesh generator is `data/rabbits/main_meshrabbits.py`.
These files are distributed under the repository's MIT license. UVs, images,
and other generator inputs are unnecessary for the constant-shader studies.

`legacy_elements/` holds verbatim one-element coordinate, connectivity and
displacement tables from `data/edge/` at the same commit. The fixture manifest
copies the camera positions and 800 × 500 sensor from
`src/dev_support/verifconstants.zig`. A1 exercises those fixtures in pinhole
mode alongside its manufactured shear and bulge cases.
