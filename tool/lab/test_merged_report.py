"""Unit tests use made-up durations only. No network or actual transfers."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from merged_report import audit, mid, render, score


class ReportTests(unittest.TestCase):
    def test_ties_are_not_wins(self):
        left = {1: {'s': 2}, 2: {'s': 3}, 3: {'s': 4}}
        right = {3: {'s': 3}, 1: {'s': 2}, 2: {'s': 4}}
        self.assertEqual(score(left, right, 's'), (0, 1))

    def test_median_and_paired_outcomes_are_separate(self):
        left = {1: {'s': 3}, 2: {'s': 1}, 3: {'s': 2}}
        right = {1: {'s': 6}, 2: {'s': 4}, 3: {'s': 1}}
        self.assertEqual(score(left, right, 's'), (-0.5, 2))

    def test_incomplete_resource_samples_are_blank(self):
        self.assertIsNone(mid({1: {'cpu': 1}, 2: {'cpu': None}}, 'cpu'))

    def test_trial_ids_must_match(self):
        with self.assertRaises(ValueError):
            score({1: {'s': 1}}, {2: {'s': 2}}, 's')

    def test_blip_is_visible_but_not_scored_without_trials(self):
        sample = dict(reported=2, synced=3, setup=1, after=1, flush=1, cpu=None, rss=None)
        data = {('Linux', ('uncapped', 128, 65536)): {
            engine: {1: sample} for engine in ('Bytween', 'LocalSend')}}
        rows, pairs, github, reddit = render(data, 'run', 'source', 1)
        for draft in (github, reddit):
            self.assertIn('| Linux | Blip | Unmeasured | Unmeasured |', draft)
            self.assertIn('verified email sign-in', draft)
        self.assertEqual([r['reference'] for r in pairs], ['LocalSend'])
        self.assertEqual([r['engine'] for r in rows], ['Bytween', 'LocalSend'])

    def test_no_report_from_partial_inputs(self):
        with TemporaryDirectory() as path:
            raw = Path(path)
            (raw/'storage').mkdir()
            (raw/'storage/storage.jsonl').write_text('')
            with self.assertRaises(ValueError):
                audit(raw, 'a'*40)


if __name__ == '__main__':
    unittest.main()
