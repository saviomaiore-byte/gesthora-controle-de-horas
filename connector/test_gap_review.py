import datetime as dt
import unittest
from unittest import mock

import gap_review


class GapReviewTests(unittest.TestCase):
    def test_activitywatch_is_clipped_to_gap_and_only_advisory(self):
        start = dt.datetime.fromisoformat('2026-10-02T10:00:00-03:00')
        end = dt.datetime.fromisoformat('2026-10-02T10:10:00-03:00')
        rows = [
            {'minute_start': '2026-10-02T09:59:00-03:00',
             'active_seconds': 60, 'context_label': 'Antes'},
            {'minute_start': '2026-10-02T10:02:00-03:00',
             'active_seconds': 45, 'context_label': 'Cliente A'},
            {'minute_start': '2026-10-02T10:11:00-03:00',
             'active_seconds': 60, 'context_label': 'Depois'},
        ]
        with mock.patch.object(gap_review.core, 'collect',
                               return_value=(rows, 'captured')):
            result = gap_review.suggest_gap(start.date(), start, end, 'PC')
        self.assertEqual(result['source'], 'ActivityWatch')
        self.assertEqual(result['minutes'], 1)
        self.assertEqual(result['contexts'], ['Cliente A'])

    def test_unavailable_activitywatch_returns_no_suggestion(self):
        start = dt.datetime.fromisoformat('2026-10-02T10:00:00-03:00')
        with mock.patch.object(gap_review.core, 'collect',
                               side_effect=OSError('sem ActivityWatch')):
            self.assertIsNone(gap_review.suggest_gap(
                start.date(), start, start + dt.timedelta(minutes=10), 'PC'))

