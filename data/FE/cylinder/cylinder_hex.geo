//==============================================================================
// Gmsh 3D pure-hexahedral O-grid cylinder (for HEX8/HEX20/HEX27 -> QUAD4/8/9)
//==============================================================================
SetFactory("Built-in");

General.Terminal = 1;

//_* MOOSEHERDER VARIABLES - START
file_name = "cylinder_hex.msh";
cyl_height = 25e-3;
cyl_diam = 25e-3;
elem_order = 2;
second_order_incomplete = 0; // 0 -> HEX27 (QUAD9), 1 -> HEX20 (QUAD8)
num_threads = 4;
//** MOOSEHERDER VARIABLES - END

R = cyl_diam / 2.0;
a = 0.45 * R;         // Inner square half-side
d = R / Sqrt(2.0);    // Outer circle 45-deg coordinates

n_c = 8;              // Divisions per quadrant (32 around circumference)
n_r = 4;              // Radial divisions from inner square to outer circle
n_h = 10;             // Axial divisions along cylinder height

// Center point (for circle arcs only)
p_ctr = newp; Point(p_ctr) = {0.0, 0.0, 0.0};

// Inner square corners on y = 0 (CCW in XZ plane looking from +Y -> actually
// in OpenGL/Riley +X right, +Y up, +Z out; extruded along +Y so normal is -Y on base)
p_i0 = newp; Point(p_i0) = { a, 0.0,  a};
p_i1 = newp; Point(p_i1) = {-a, 0.0,  a};
p_i2 = newp; Point(p_i2) = {-a, 0.0, -a};
p_i3 = newp; Point(p_i3) = { a, 0.0, -a};

// Outer circle 45-degree points on y = 0
p_o0 = newp; Point(p_o0) = { d, 0.0,  d};
p_o1 = newp; Point(p_o1) = {-d, 0.0,  d};
p_o2 = newp; Point(p_o2) = {-d, 0.0, -d};
p_o3 = newp; Point(p_o3) = { d, 0.0, -d};

// Inner square edges
l_i0 = newl; Line(l_i0) = {p_i0, p_i1};
l_i1 = newl; Line(l_i1) = {p_i1, p_i2};
l_i2 = newl; Line(l_i2) = {p_i2, p_i3};
l_i3 = newl; Line(l_i3) = {p_i3, p_i0};

// Outer circle arcs
c_o0 = newl; Circle(c_o0) = {p_o0, p_ctr, p_o1};
c_o1 = newl; Circle(c_o1) = {p_o1, p_ctr, p_o2};
c_o2 = newl; Circle(c_o2) = {p_o2, p_ctr, p_o3};
c_o3 = newl; Circle(c_o3) = {p_o3, p_ctr, p_o0};

// Radial spokes
l_r0 = newl; Line(l_r0) = {p_i0, p_o0};
l_r1 = newl; Line(l_r1) = {p_i1, p_o1};
l_r2 = newl; Line(l_r2) = {p_i2, p_o2};
l_r3 = newl; Line(l_r3) = {p_i3, p_o3};

// Transfinite curves
Transfinite Curve {l_i0, l_i1, l_i2, l_i3, c_o0, c_o1, c_o2, c_o3} = n_c + 1;
Transfinite Curve {l_r0, l_r1, l_r2, l_r3} = n_r + 1;

// 5 base surfaces (1 center square + 4 radial blocks)
cl_c = newll; Curve Loop(cl_c) = {l_i0, l_i1, l_i2, l_i3};
s_c  = news;  Plane Surface(s_c) = {cl_c};

cl_0 = newll; Curve Loop(cl_0) = {l_i0, l_r1, -c_o0, -l_r0};
s_0  = news;  Plane Surface(s_0) = {cl_0};

cl_1 = newll; Curve Loop(cl_1) = {l_i1, l_r2, -c_o1, -l_r1};
s_1  = news;  Plane Surface(s_1) = {cl_1};

cl_2 = newll; Curve Loop(cl_2) = {l_i2, l_r3, -c_o2, -l_r2};
s_2  = news;  Plane Surface(s_2) = {cl_2};

cl_3 = newll; Curve Loop(cl_3) = {l_i3, l_r0, -c_o3, -l_r3};
s_3  = news;  Plane Surface(s_3) = {cl_3};

Transfinite Surface {s_c, s_0, s_1, s_2, s_3};
Recombine Surface {s_c, s_0, s_1, s_2, s_3};

// Extrude all 5 base surfaces along +Y to form pure-hex cylinder
out_c[] = Extrude {0, cyl_height, 0} { Surface{s_c}; Layers{n_h}; Recombine; };
out_0[] = Extrude {0, cyl_height, 0} { Surface{s_0}; Layers{n_h}; Recombine; };
out_1[] = Extrude {0, cyl_height, 0} { Surface{s_1}; Layers{n_h}; Recombine; };
out_2[] = Extrude {0, cyl_height, 0} { Surface{s_2}; Layers{n_h}; Recombine; };
out_3[] = Extrude {0, cyl_height, 0} { Surface{s_3}; Layers{n_h}; Recombine; };

// Physical groups matching cylinder_comp.i BCs
Physical Volume("cyl-vol") = {out_c[1], out_0[1], out_1[1], out_2[1], out_3[1]};
Physical Surface("bc-base-disp") = {s_c, s_0, s_1, s_2, s_3};
Physical Surface("bc-top-disp") = {out_c[0], out_0[0], out_1[0], out_2[0], out_3[0]};
Physical Surface("cyl-surf-vis") = {out_0[4], out_1[4], out_2[4], out_3[4]};

General.NumThreads = num_threads;
Mesh.ElementOrder = elem_order;
Mesh.SecondOrderLinear = 0;
Mesh.SecondOrderIncomplete = second_order_incomplete;
Mesh.HighOrderOptimize = 2;
Mesh 3;

Save Str(file_name);
