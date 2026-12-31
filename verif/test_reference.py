# --------------------------------------------------------------------------------------
# Riley: A High Performance Rasteriser for DIC UQ
#
# Copyright (c) 2025-2026 scepticalrabbit (Lloyd Fletcher) and James Panayis
# Licensed under the MIT License (see LICENSE file for details)
#
# Authors: scepticalrabbit (Lloyd Fletcher), James Panayis
# --------------------------------------------------------------------------------------
"""Deterministic checks of the verification code, independent of native binaries."""
import csv
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

import verif_params as p
from boundary import converged_mask
from common import camera, preflight
from material import FAMILIES, forward as material_forward, parent_nodes, ref_checks
from material import project as project_material
from multiroot import GOLD_HEADER, checkpoint, csv_write
from multiroot_geometry import interior_fold, manufactured, validate
from multiroot_oracle import oracle_answer, qualify_answers
from rabbits import compose_visibility
from reference import NODES, align, evaluate, from_native, polynomial, project, reverse_native, tensor


class References(unittest.TestCase):
    def test_interpolation_and_coordinate_conversion(self):
        for element, nodes in NODES.items():
            with self.subTest(element=element):
                shape = polynomial(element, np.eye(len(nodes)))
                np.testing.assert_allclose(evaluate(shape,nodes),np.eye(len(nodes)),atol=1e-14)
                grid=tensor(element,11)
                np.testing.assert_allclose(evaluate(shape,grid).sum(axis=1),1,atol=1e-14)
                np.testing.assert_allclose(from_native(element,reverse_native(element,grid)),grid,atol=1e-14)

    def test_independent_projection_and_bracket_translation(self):
        point=np.array((.05,.025,1.))
        cam=camera(size=(40,32))
        f=cam["focal"]/cam["pitch"]
        np.testing.assert_allclose(project(point,cam),[20+.05*f,16+.025*f])
        for lens in ("none", *p.DISTORTION_CASES):
            cam=camera(lens=lens)
            raster=project(point,cam)
            for delta in ((-p.B2_TOL,0),(p.B2_TOL,0),(0,-p.B2_TOL),(0,p.B2_TOL)):
                represented,pixel,residual=align(cam,point,raster,delta)
                self.assertLess(residual,p.ALIGNMENT)
                np.testing.assert_allclose(project(point,represented)-pixel,delta,atol=p.ALIGNMENT)

    def test_silhouette_known_mask(self):
        cam=camera(size=(12,10))
        f=cam["focal"]/cam["pitch"]
        corners=np.column_stack(((np.array(((3,2),(10,2),(10,8),(3,8)))-cam["principal"])/f,np.ones(4)))
        mask,ties,changes,_,stable=converged_mask("quad4",corners,cam)
        expected=np.zeros((10,12),bool)
        expected[2:8,3:10]=True
        self.assertTrue(stable)
        self.assertFalse(ties.any())
        self.assertEqual(changes[-2:],[0,0])
        np.testing.assert_equal(mask,expected)

    def test_closed_form_material_inverses(self):
        for element,families in FAMILIES.items():
            for family in families:
                with self.subTest(element=element,family=family):
                    ref_checks(family,element)

    def test_material_baseline_uses_native_winding(self):
        cam = camera(size=(40,32))
        focal_px = cam["focal"]/cam["pitch"]
        for element, families in FAMILIES.items():
            parent = parent_nodes(element)
            for family in families:
                with self.subTest(element=element, family=family):
                    xyz = material_forward(family, 0, parent)
                    np.testing.assert_array_equal(xyz[:, :2], parent)
                    np.testing.assert_array_equal(xyz[:, 2], -np.ones(len(parent)))
                    normal = np.cross(xyz[1]-xyz[0], xyz[2]-xyz[0])
                    self.assertGreater(normal @ -xyz[0], 0)
                    expected = np.column_stack((20+focal_px*parent[:, 0], 16-focal_px*parent[:, 1]))
                    np.testing.assert_allclose(project_material(xyz, cam), expected)

    def test_fold_topology_and_csv_schema(self):
        for element in ("quad8","quad9"):
            for tag,value in (("E",.98),("F",.998)):
                points,_=interior_fold(element,tag,value)
                error,details=validate(element,points,np.ptp(points,axis=0).max())
                self.assertIsNone(error)
                self.assertTrue(all(row["centred_or_off_centre"][tag=="F"]
                                    for row in details["validity_levels"]))
        import json
        points,info=manufactured("tri6","D")
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            checkpoint(("tri6",0,points,info,True),root)
            dest=root/"roots.csv"
            csv_write(dest,"tri6",[root/"tri6_00000.json.gz"],camera())
            with dest.open() as stream:
                rows=csv.DictReader(stream)
                self.assertEqual(tuple(rows.fieldnames),GOLD_HEADER)
                first=next(rows)
            self.assertEqual(first["oracle_status"],"analytic")
            values=json.loads(first["expected_roots_json"])
            self.assertEqual(len(values),3)
            self.assertEqual([value["depth"] for value in values],sorted(value["depth"] for value in values))
            self.assertEqual(first["nearest_root_index"],"0")
            self.assertGreaterEqual(int(first["nearest_front_root_index"]),0)

    def test_oracle_rejects_overlapping_root_estimates(self):
        nodes,_=manufactured("quad8","control")
        uv=np.array((.4,.5))
        xyz=evaluate(polynomial("quad8",nodes),uv)
        ray=xyz[:2]/xyz[2]
        root=dict(xi=uv[0],eta=uv[1],depth=xyz[2],facing_cosine=1,
                  front_facing=True,reprojection_error_px=0)
        answer=oracle_answer([root,dict(root)],41,[],[])
        qualify_answers("quad8",nodes,np.array([ray]),[answer])
        self.assertEqual(answer["oracle_status"],"unresolved")
        self.assertIsNone(answer["nearest_front_root_index"])
        self.assertEqual(answer["issues"],["root uncertainty intervals overlap"])

    def test_visibility_pixelwise_order(self):
        a=np.array([[1,0,1],[0,0,1]])
        b=np.array([[.5,.5,0],[0,.5,.5]])
        near_a,mask=compose_visibility(a,b,1e-6)
        near_b,_=compose_visibility(a,b,-1e-6)
        self.assertEqual(mask.sum(),2)
        self.assertEqual(np.count_nonzero(near_a!=near_b),2)
        np.testing.assert_equal(near_a[mask],1)
        np.testing.assert_equal(near_b[mask],.5)

    def test_preflight_reports_missing_binaries(self):
        with mock.patch("common.os.access",return_value=False):
            with self.assertRaisesRegex(SystemExit,"compile_verif.py"):
                preflight(("B2","D"))


if __name__ == "__main__":
    unittest.main()
