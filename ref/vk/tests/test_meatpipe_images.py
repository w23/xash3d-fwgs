import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from meatpipe_images import Extent, ImageConfig, ImagePlan


class ImagePlanTest(unittest.TestCase):
    def plan(self, names, passes, config=None, history=None, formats=None, read_write=()):
        resources = [
            SimpleNamespace(
                name=name,
                type=SimpleNamespace(type=3, count=1, image_format=(formats or {}).get(name, 2)),
                dependency=(history or {}).get(name),
            )
            for name in names
        ]
        compiled_passes = []
        for step, uses in enumerate(passes):
            bindings = [
                SimpleNamespace(getResource=lambda i=i: resources[i],
                                write=write, read_write=(step, i) in read_write,
                                create=write or names[i] in (history or {}))
                for i, write in uses
            ]
            compiled_passes.append(SimpleNamespace(bindings=lambda bindings=bindings: bindings))
        return ImagePlan(resources, compiled_passes, ImageConfig(config or {}), 3)

    def test_ping_pong_reuses_only_after_the_last_pass(self):
        plan = self.plan(
            ('a', 'b', 'c', 'd'),
            [[(0, True)], [(0, False), (1, True)], [(1, False), (2, True)],
             [(2, False), (3, True)]],
        )
        self.assertEqual(plan.indexes, {0: 0, 1: 1, 2: 0, 3: 1})

    def test_repeated_write_keeps_the_entire_lifetime_live(self):
        plan = self.plan(
            ('atlas', 'scratch'),
            [[(0, True)], [(1, True)], [(0, True)], [(0, False)]],
        )
        self.assertNotEqual(plan.indexes[0], plan.indexes[1])

    def test_accumulation_keeps_one_slot_and_releases_each_input(self):
        plan = self.plan(
            ('color', 'direct', 'bounce', 'reflection'),
            [[(1, True)], [(0, True), (1, False)], [(2, True)], [(0, True), (2, False)],
             [(3, True)], [(0, True), (3, False)], [(0, False)]],
            read_write={(3, 0), (5, 0)},
        )
        self.assertEqual(plan.physical_images, 2)
        self.assertEqual(plan.indexes[1], plan.indexes[2])
        self.assertEqual(plan.indexes[2], plan.indexes[3])

    def test_images_with_different_formats_or_extents_do_not_share_a_slot(self):
        plan = self.plan(
            ('color', 'depth', 'half'),
            [[(0, True)], [(1, True)], [(2, True)]],
            config={'extents': {'half': {'divisor': [2, 2], 'images': ['half']}}},
            formats={'depth': 3},
        )
        self.assertEqual(plan.physical_images, 3)

    def test_history_inherits_extent_and_keeps_both_allocations(self):
        plan = self.plan(
            ('current', 'prev_current', 'after', 'atlas'),
            [[(1, False), (0, True)], [(2, True)], [(3, True)]],
            config={'persistent': ['atlas'], 'extents': {
                'half': {'divisor': [2, 2], 'images': ['current', 'after', 'atlas']},
            }},
            history={'prev_current': 0},
        )
        self.assertEqual(plan.physical_images, 4)
        history_resource = plan.physical[plan.indexes[1]]
        self.assertEqual(history_resource.extent, Extent((2, 2)))
        self.assertEqual(history_resource.dependency, 0)

    def test_completed_history_reads_share_the_current_image(self):
        plan = self.plan(
            ('current', 'prev_current'),
            [[(1, False)], [(0, True)]],
            config={'single_history': ['current']},
            history={'prev_current': 0},
        )
        self.assertEqual(plan.physical_images, 1)
        self.assertTrue(plan.physical[0].single_history)
        self.assertIsNone(plan.physical[0].dependency)
        self.assertEqual(plan.binding_index(1, 0), plan.binding_index(0, 1))
        self.assertFalse(plan.copies)

    def test_snapshot_stays_live_through_the_last_history_read(self):
        plan = self.plan(
            ('current', 'prev_current', 'before', 'during', 'after'),
            [[(1, False), (2, True)], [(0, True), (1, False)], [(1, False), (3, True)], [(4, True)]],
            config={'single_history': ['current']},
            history={'prev_current': 0},
        )
        self.assertEqual(dict(plan.copies), {1: [(0, 1)]})
        self.assertEqual(plan.binding_index(1, 0), plan.indexes[0])
        self.assertEqual(plan.binding_index(1, 1), plan.indexes[1])
        self.assertEqual(plan.binding_index(1, 2), plan.indexes[1])
        self.assertEqual(plan.indexes[1], plan.indexes[2])
        self.assertEqual(plan.indexes[1], plan.indexes[4])
        self.assertNotEqual(plan.indexes[1], plan.indexes[3])

    def test_single_history_requires_a_write_only_first_use(self):
        with self.assertRaisesRegex(ValueError, 'write-only first use'):
            self.plan(
                ('current', 'prev_current'),
                [[(0, False), (1, False)], [(0, True)]],
                config={'single_history': ['current']},
                history={'prev_current': 0},
            )


if __name__ == '__main__':
    unittest.main()
