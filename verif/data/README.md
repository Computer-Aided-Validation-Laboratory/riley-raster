# Standalone verification data

`a1_a2_inputs.json` records the legacy A1/A2 camera positions and 800 × 500
sensor from `src/dev_support/verifconstants.zig` at commit `1e06ed65`.
A1 reads its coordinate, connectivity, and displacement tables from
`data/edge/`.

Cases E and F read the committed coordinate and connectivity tables in
`data/rabbits/`. The meshes use Riley native node ordering and metre
units. The constant-shader studies use no UV tables or textures.
