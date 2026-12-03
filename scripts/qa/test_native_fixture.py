"""Unit tests for scripts/qa/native-fixture (no database or network).

Run from the repository root: python3 -m unittest scripts/qa/test_native_fixture.py
"""
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.dont_write_bytecode = True
_path = Path(__file__).resolve().parent / 'native-fixture'
_loader = importlib.machinery.SourceFileLoader('native_fixture', str(_path))
_spec = importlib.util.spec_from_loader('native_fixture', _loader)
fixture = importlib.util.module_from_spec(_spec)
_loader.exec_module(fixture)

PLANTED = {'PGHOSTADDR': '203.0.113.7', 'PGSERVICE': 'remote', 'PGHOST': 'db.example.com', 'PGPORT': '6543',
           'PGUSER': 'someone', 'PGDATABASE': 'csg_learning_development', 'PGSSLMODE': 'require', 'PGPASSFILE': '/tmp/x'}
STATE = {'database': 'csg_qa_native_unit', 'issuer': 'https://native-qa.clerk.invalid', 'api_port': 3999}


class LibpqEnvironmentTest(unittest.TestCase):
    def test_rails_env_drops_planted_pg_variables(self):
        with mock.patch.dict(os.environ, PLANTED):
            for schools in ('off', 'on'):
                env = fixture.rails_env(STATE, schools)
                self.assertEqual([key for key in env if key.startswith('PG')], [])
                self.assertEqual(env['DATABASE_URL'], 'postgresql://localhost/csg_qa_native_unit')
                fixture.assert_database(env, STATE['database'])

    def test_harbor_demo_school_is_active_only_when_seeded(self):
        self.assertEqual(fixture.rails_env(STATE, 'on')['ACTIVE_SCHOOL_SLUGS'], 'csg,actualize-demo')
        self.assertEqual(fixture.rails_env(dict(STATE, harbor_demo=True), 'on')['ACTIVE_SCHOOL_SLUGS'],
                         'csg,actualize-demo,harbor-demo')
        self.assertNotIn('ACTIVE_SCHOOL_SLUGS', fixture.rails_env(dict(STATE, harbor_demo=True), 'off'))

    def test_harbor_demo_refuses_schools_off_before_any_side_effect(self):
        args = mock.Mock(harbor_demo=True, schools='off')
        with mock.patch.object(fixture, 'node') as node, mock.patch.object(fixture.qa_run, 'command') as command:
            with self.assertRaisesRegex(SystemExit, '--harbor-demo needs --schools on'):
                fixture.up(args)
        node.assert_not_called()
        command.assert_not_called()

    def test_drop_environment_drops_planted_pg_variables(self):
        url = 'postgresql://localhost/csg_qa_native_unit'
        with mock.patch.dict(os.environ, PLANTED):
            env = fixture.clean_env({'DATABASE_URL': url, 'PRIMARY_DATABASE_URL': url})
        self.assertNotIn('PGHOSTADDR', env)
        self.assertEqual([key for key in env if key.startswith('PG')], [])
        fixture.assert_database(env, STATE['database'])

    def test_assert_database_refuses_a_remaining_pg_variable(self):
        url = 'postgresql://localhost/csg_qa_native_unit'
        env = {'DATABASE_URL': url, 'PRIMARY_DATABASE_URL': url, 'PGHOSTADDR': '203.0.113.7'}
        with self.assertRaisesRegex(RuntimeError, 'PGHOSTADDR'):
            fixture.assert_database(env, STATE['database'])

    def test_assert_database_refuses_default_dev_and_mismatched_urls(self):
        for forbidden in ('csg_learning_development', 'api_development'):
            dev = f'postgresql://localhost/{forbidden}'
            with self.assertRaisesRegex(RuntimeError, forbidden):
                fixture.assert_database({'DATABASE_URL': dev, 'PRIMARY_DATABASE_URL': dev}, forbidden)
        ok = 'postgresql://localhost/csg_qa_native_unit'
        dev = 'postgresql://localhost/csg_learning_development'
        with self.assertRaisesRegex(RuntimeError, 'Both database URLs'):
            fixture.assert_database({'DATABASE_URL': ok, 'PRIMARY_DATABASE_URL': dev}, STATE['database'])


class PasswordTest(unittest.TestCase):
    def test_summary_explains_how_to_copy_the_password_without_printing_it(self):
        import contextlib
        import io
        import json
        secret = 'per-run-secret-value-123456'
        with tempfile.TemporaryDirectory() as directory:
            clerk = Path(directory) / 'clerk.json'
            clerk.write_text(json.dumps({'mode': 'clerk', 'issuer': 'https://x.clerk.accounts.dev', 'publishableKey': 'pk_test_x',
                                         'password': secret, 'users': {'learner': {'railsId': 3, 'email': 'l@example.com'}}}))
            output = io.StringIO()
            state = dict(STATE, schools='off', processes=[{'pid': 1}])
            with mock.patch.object(fixture, 'CLERK_STATE', clerk), contextlib.redirect_stdout(output):
                fixture.print_summary(state)
        self.assertNotIn(secret, output.getvalue())
        self.assertIn('pbcopy', output.getvalue())


class StopProcessesTest(unittest.TestCase):
    def test_reaps_its_own_child_instead_of_timing_out(self):
        child = subprocess.Popen(['sleep', '30'], start_new_session=True)
        try:
            state = {'processes': [{'pid': child.pid, 'identity': fixture.qa_run.identity(child.pid), 'ready': True}]}
            with tempfile.TemporaryDirectory() as directory, mock.patch.object(fixture, 'FILE', Path(directory) / 'state.json'):
                fixture.stop_processes(state)  # raised "did not stop" while the child stayed <defunct>
            self.assertEqual(state['processes'], [])
        finally:
            if child.poll() is None:
                child.kill()


if __name__ == '__main__':
    unittest.main()
