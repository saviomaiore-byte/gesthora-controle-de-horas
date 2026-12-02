import tempfile
import unittest
from pathlib import Path

import agent_supervisor


class SupervisorTests(unittest.TestCase):
    def test_restarts_child_with_backoff_without_login(self):
        launched = []
        delays = []
        states = []

        class Child:
            def wait(self):
                return 1

        def spawn():
            launched.append('run')
            return Child()

        agent_supervisor.supervise(
            spawn, lambda: len(launched) >= 3,
            lambda state, detail: states.append(state),
            delays.append, lambda: 0)
        self.assertEqual(launched, ['run', 'run', 'run'])
        self.assertEqual(delays, [1, 2])
        self.assertIn('restarting', states)

    def test_second_supervisor_cannot_hold_same_lock(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'supervisor.lock'
            first = agent_supervisor.SingleInstance(path)
            second = agent_supervisor.SingleInstance(path)
            self.assertTrue(first.acquire())
            self.assertFalse(second.acquire())
            first.release()
            self.assertTrue(second.acquire())
            second.release()

