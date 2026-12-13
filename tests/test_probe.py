import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools'))
from roam_probe import summarize


class Probe(unittest.TestCase):
    def setUp(self):
        self.data = {str(n): [[i, i+1] for i in range(0, 3000, n)] for n in (5, 20)}

    def test_loss_and_reordering(self):
        for row in self.data['5']:
            if 1500 <= row[0] < 1550:
                row[1] = None
        self.data['20'][75][1] = None
        self.data['20'][76][1] = 1600
        r = summarize(self.data, 1, [(1.4, 1.8)])
        self.assertEqual(r['p95_excess_ms'], 50)
        self.assertEqual(r['windows'][0]['missing_20ms'], 1)

    def test_invalid_window_and_sender_stall(self):
        del self.data['5'][300:310]
        r = summarize(self.data, 1, [(1.4, 1.8)])
        self.assertTrue(r['windows'][0]['sender_stall'])
        self.assertIsNone(r['p95_excess_ms'])
        with self.assertRaises(ValueError):
            summarize(self.data, 1, [(0, 1)])

    def test_unbounded(self):
        for row in self.data['5']:
            if row[0] >= 1500:
                row[1] = None
        self.assertIsNone(summarize(self.data, 1, [(1.4, 1.8)])['windows'][0]['excess_ms'])
