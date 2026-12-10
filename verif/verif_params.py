"""Paper verification settings. Lengths in metres, raster distances in pixels."""
RUN_CASES = ("A1", "A2", "B1", "B2", "C1", "C2", "D", "E", "F")
ELEMENTS = ("tri3", "tri6", "quad4", "quad8", "quad9")
HIGH_ORDER = ("tri6", "quad8", "quad9")
BUILD_MODE = "ReleaseFast"
BUILD_TARGET = "native"
SMOKE_MODE = False
RENDER_THREADS = 12
RENDER_BATCH = 128
MAX_BATCH_BYTES = 384 * 1024**2
FAILURE_ARTIFACT_LIMIT = 32
OUTPUT_DIR = "out"
GOLD_ROOT = "gold/verif_new"
SEED = 20261205
SIZE = (1024, 1024)
PITCH = 5.3e-6
FOCAL = .05
ACCURACY = 1e-4
ALIGNMENT = 1e-9
REFERENCE_ACCURACY = 1e-8
CENTRE = (512, 512)
CORNER = (900, 900)

A1_GRID = 101
A1_SHEARS = (0, .25, .5)
A1_BULGES = (-.15, 0, .15)
# Zero-based legacy deformation frames outside the observed stable sweeps.
# Bulge limits follow the manuscript and differ by element and direction.
A1_LEGACY_BULGE_EXCLUDED_FRAMES = {
    "tri6": (0, 9, 10, 11, 12),
    "quad8": (0, 1, 10, 11, 12),
    "quad9": (0, 1, 10, 11, 12),
}
# Displacement is sampled in 0.05L increments. Frames 2–10 include ±0.20L.
A1_LEGACY_TANGENTIAL_EXCLUDED_FRAMES = (0, 1, 11, 12)
A2_GRID = 101

B_WIDTHS = (5, 50, 500, 1000)
B_ROTATIONS = (0, 1, 30, 45)
B_SHEARS = (.25, .5)
B_BULGES = (.05, .15)
B_TRI_INWARD_BULGE_MAX = .10
B_FRAME_MARGIN_PX = 2
B_INCLINATION = 45
B_CENTRE_BUBBLE = .05
B_DEFAULT_WIDTH = 500
B_DEFAULT_ANGLE = 30
B1_EDGE_SAMPLES = 4096
B1_DOUBLINGS = 4
B1_STABLE = 2
B1_BOUNDARY_TOL = 1e-5
# Interior points close to the tilted hypotenuse (triangles) or top edge
# (quadrilaterals). Use the same targets for the corresponding linear controls.
B1_TARGET_PARENT_TRI = (.9957795, .00417724)
B1_TARGET_PARENT_QUAD = (.98893687, .99998605)
B1_STRESS_OUTWARD_BULGE = .20
# Synthetic Brown–Conrady radial stress presets, exclusive to B1.
B1_STRESS_RADIAL_K1 = {"stress_barrel": -1.0, "stress_pincushion": 1.0}
B2_TOL = 1e-5
B2_POINTS = 5
B2_MARGIN = .01
B2_MIN_NORMAL = .1

C1_BOUNDARY_TOL = 1e-9
C_WIDTHS = (5, 10, 50, 100, 500, 1000)
C_LEVELS = (-.9, -.5, -.25, 0, .25, .5, .9)
# The in-plane Tri6 warp moves a midside node by |delta|/4 of its edge length.
C_TRI6_IN_PLANE_LEVELS = (-.75, -.5, -.25, 0, .25, .5, .75)
C_ROTATIONS = (0, 15, 30, 45)
C_RATIOS = (1, 2, 5)
C_POSITIONS = (CENTRE, (512.25, 512.75), (900, 512), CORNER)
C_BASE_LEVEL = .25
C_MAX_MIDSIDE_OFFSET_FRACTION = .20  # Relative to the undeformed 3D edge length.
C_RESCALED_MIDSIDE_FAMILIES = ("T6-C", "Q8-C", "Q9-C")
C_MIDSIDE_ROUNDOFF_MARGIN = 1e-8
C_LHS = 50
C2_POINTS = 10
C2_MARGIN = .01
C2_WIDTHS = (50, 500, 1000)

D_ACCEPTED = 1000
D_ATTEMPT_FACTOR = 20
D_RANDOM_RAYS = 128
D_DETERMINISTIC_RAYS = 1024
D_SEED_GRIDS = (21, 41, 81, 161)
D_VALIDITY_GRIDS = (17, 33, 65)
D_ORACLE_TOL = 1e-9
D_PARENT_TOL = 1e-10
D_MERGE = 1e-8
D_DEPTH_TOL = 1e-9
D_MIN_SINGULAR = 1e-6
D_ORACLE_ITERATIONS = 55
D_SMOKE_GEOMETRIES = 2
D_SMOKE_RAYS = 8
D_STRESS_RANGES = (.085, .13, .30)
D_ORDINARY_RANGES = (.025, .035, .09)
D_FOLD_LOCATIONS = (.001, .01, .05, .10, .25, .50, .75, .90)
D_FOLD_ANGLES = (0, 15, 30, 45, 60, 90)
D_PIXEL_WIDTHS = (5, 50, 500, 1000)
D_DEPTH_RATIOS = (2, 5, 10, 50, 100)
D_ASPECTS = (1, 2, 5, 10)
D_CROP = (24, 24)
D_FAMILY_LHS = 4

E_SIZES = ((160, 100), (640, 400))
E_SS = (1, 2, 4, 8, 16, 32)
E_FOV_SCALE = 1.02
F_PLANAR_ROUNDOFF = 1e-14
F_SIZE = (1200, 600)
F_FOV_SCALE = 1.01
F_OVERLAP = (.85, .8)
F_GAPS = (1e-2, 1e-3, 1e-4, 1e-5, 1e-6)
F_PAIRS = (("tri3", "tri6"), ("quad4", "quad8"), ("quad4", "quad9"))

# Exact coefficient records copied from src/dev_support/verifconstants.zig.
def brown(k1, k2, p1=0, p2=0):
    return dict(k1=k1, k2=k2, p1=p1, p2=p2)


def poly(x, y):
    return [component for pair in zip(x, y, strict=True) for component in pair]


QUADRATIC = poly((0,.01,0,0,.5,0), (0,0,-.01,.5,0,0))
CUBIC = QUADRATIC + poly((2,0,0,0), (0,0,0,-2))
ASYMMETRIC = brown(-.08,.015,.001,-.001)
COMBINED = brown(-.05,.01,.001,-.001)
EXTENDED = dict(COMBINED, k4=.02, k5=-.005)
LENSES = {
    "none": {},
    "mild_barrel": dict(kind="brown", brown=brown(-.05,.01)),
    "mild_pincushion": dict(kind="brown", brown=brown(.05,-.01)),
    "strong_barrel": dict(kind="brown", brown=brown(-.15,.03)),
    "mixed_asymmetric": dict(kind="brown", brown=ASYMMETRIC),
    "brown_conrady_ext": dict(kind="extended", extended=EXTENDED),
    "poly_quadratic": dict(kind="polynomial", polynomial=QUADRATIC),
    "poly_cubic": dict(kind="polynomial", degree=3, polynomial=CUBIC),
    "brown_conrady_polynomial": dict(kind="brown_polynomial", brown=COMBINED, polynomial=QUADRATIC),
    "brown_conrady_ext_polynomial": dict(kind="extended_polynomial", extended=EXTENDED, polynomial=QUADRATIC),
}
A2_CONTROL_LENS = "brown_conrady_zero"
A2_LENSES = (A2_CONTROL_LENS, *(lens for lens in LENSES if lens != "none"))
LENSES[A2_CONTROL_LENS] = dict(kind="brown", brown=brown(0, 0))

PIPELINE_LENSES = ("mild_barrel", "mild_pincushion", "mixed_asymmetric", "brown_conrady_polynomial")
