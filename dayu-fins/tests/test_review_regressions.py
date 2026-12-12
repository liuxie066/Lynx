"""Review regressions use synthetic workspaces/contact bytes; no network or daily environment writes."""
import importlib.util
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import pytest
from dayu_fins import cli, models, runtime
from test_contract import workspace, call

@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    def blocked(*a, **kw): raise AssertionError('Network forbidden')
    monkeypatch.setattr(socket.socket, 'connect', blocked)


@pytest.fixture
def corrupt_contact(tmp_path, monkeypatch):
    file = tmp_path / 'sec-user-agent'
    file.write_bytes(b'Jane Synthetic jane@example.org\xff\xfe')
    file.chmod(0o600)
    monkeypatch.setenv('SEC_USER_AGENT_FILE', str(file))
    monkeypatch.delenv('SEC_USER_AGENT', raising=False)
    return file


def test_corrupt_contact_does_not_block_probes_template_or_all_read_tools(workspace, corrupt_contact, capsys):
    for args in [
        ['status', '--workspace', str(workspace)], ['tools', 'list'], ['template', '--path-only'],
        ['models', 'status', '--models-dir', str(workspace/'missing-models')],
    ]:
        code, response, err = call(capsys, *args)
        assert code == 0, response
        if args[0] == 'status': assert response['data']['secUserAgentConfigured'] is False
        assert 'Jane Synthetic' not in json.dumps(response) + err
    base = dict(ticker='ZZZZ', document_id='synthetic-2025')
    tools = [
        ('list_documents', dict(ticker='ZZZZ')), ('get_document_sections', base),
        ('read_section', dict(base, ref='s_0001')), ('search_document', dict(base, query='Revenue')),
        ('list_tables', base), ('get_table', dict(base, table_ref='t_0001')),
        ('get_page_content', dict(base, page_no=1)),
        ('get_financial_statement', dict(base, statement_type='income_statement')), ('query_xbrl_facts', base),
    ]
    for name, args in tools:
        code, response, err = call(capsys, 'tools', 'call', name, '--workspace', str(workspace), '--args', json.dumps(args))
        assert code == 0, (name, response, err)
        assert 'Jane Synthetic' not in json.dumps(response) + err
    code, response, _ = call(capsys, 'download', '--ticker', 'ZZZZ', '--workspace', str(workspace))
    assert code == 21 and response['error']['code'] == 'SEC_USER_AGENT_REQUIRED'


@pytest.mark.parametrize('source', ['explicit', 'environment', 'managed'])
def test_corrupt_contact_priority_is_unconfigured(tmp_path, capsys, monkeypatch, source):
    monkeypatch.delenv('SEC_USER_AGENT_FILE', raising=False)
    monkeypatch.delenv('SEC_USER_AGENT', raising=False)
    file = tmp_path/'plugins/dayu-filings/sec-user-agent'
    file.parent.mkdir(parents=True); file.write_bytes(b'\xff'); file.chmod(0o600)
    args = []
    if source == 'explicit':
        args = ['--sec-user-agent-file', str(file)]
        monkeypatch.setenv('SEC_USER_AGENT', 'Do not fall back fallback@example.org')
    elif source == 'environment': monkeypatch.setenv('SEC_USER_AGENT_FILE', str(file))
    else: monkeypatch.setattr(cli, 'managed_data_dir', lambda: tmp_path)
    code, response, _ = call(capsys, 'status', '--workspace', str(tmp_path), *args)
    assert code == 0 and not response['data']['secUserAgentConfigured']
    code, response, _ = call(capsys, 'download', '--ticker', 'ZZZZ', '--workspace', str(tmp_path), *args)
    assert code == 21


@pytest.mark.parametrize('ticker', ['ZZZZ', '0700'])
def test_corrupt_contact_does_not_block_real_local_process(workspace, corrupt_contact, capsys, ticker):
    code, response, err = call(capsys, 'process', '--workspace', str(workspace), '--ticker', ticker)
    assert code == 0 and response['data']['filing_summary']['processed'] == 1, (response, err)


@pytest.mark.parametrize('ticker', ['0700', '600519'])
def test_corrupt_contact_does_not_block_hk_cn_dispatch_or_rebuild(workspace, corrupt_contact, capsys, monkeypatch, ticker):
    monkeypatch.setattr(models, 'require_ready', lambda path: {'ready': True})
    monkeypatch.setattr(runtime, 'execute', lambda args: {'reachedRuntime': True})
    for rebuild in [[], ['--rebuild']]:
        code, response, _ = call(capsys, 'download', '--workspace', str(workspace), '--ticker', ticker, *rebuild)
        assert code == 0 and response['data']['reachedRuntime']


def test_corrupt_contact_does_not_block_model_actions(tmp_path, corrupt_contact, capsys, monkeypatch):
    monkeypatch.setattr(models, 'download', lambda path: {'stagedDir': str(path)})
    code, response, _ = call(capsys, 'models', 'download', '--stage-dir', str(tmp_path/'stage'))
    assert code == 0 and response['data']['stagedDir'].endswith('/stage')
    code, response, _ = call(capsys, 'models', 'verify', '--models-dir', str(tmp_path/'missing'))
    assert code == 22 and response['error']['code'] == 'MODELS_MISSING'


def load_builder():
    path = Path(__file__).parents[1]/'build.py'
    spec = importlib.util.spec_from_file_location('dayu_build', path)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module


def test_version_single_source_and_synthetic_future_version(tmp_path):
    builder = load_builder()
    assert builder.read_version(Path(__file__).parents[1]) == cli.__version__
    package = tmp_path/'package'; (package/'src/dayu_fins').mkdir(parents=True)
    (package/'src/dayu_fins/__init__.py').write_text('__version__ = "9.8.7"\n')
    metadata = '[project]\ndynamic=["version"]\n[tool.setuptools.dynamic]\nversion={attr="dayu_fins.__version__"}\n'
    (package/'pyproject.toml').write_text(metadata)
    assert builder.read_version(package) == '9.8.7'
    builder.validate_tag('dayu-fins-v9.8.7', '9.8.7')
    with pytest.raises(ValueError): builder.validate_tag('dayu-fins-v0.1.0', '9.8.7')
    (package/'pyproject.toml').write_text(metadata.replace('dynamic=["version"]', 'version="9.8.7"'))
    with pytest.raises(ValueError): builder.read_version(package)


def test_build_tag_and_old_python_fail_before_any_build(tmp_path):
    root = Path(__file__).parents[2]
    script = root/'scripts/build-dayu-fins.sh'
    env = dict(os.environ, DAYU_FINS_BUILD_PYTHON=sys.executable)
    good = subprocess.run(['bash', str(script), '--print-version', '--tag', 'dayu-fins-v'+cli.__version__], env=env, capture_output=True, text=True)
    assert good.returncode == 0 and good.stdout.strip() == cli.__version__
    output = tmp_path/'must-not-be-created'
    bad = subprocess.run(['bash', str(script), '--tier', 'light', '--tag', 'dayu-fins-v9.9.9', '--output-dir', str(output)], env=env, capture_output=True, text=True)
    assert bad.returncode == 2 and 'Release tag must equal' in bad.stderr and not output.exists()
    system = Path('/usr/bin/python3')
    if system.exists() and not subprocess.check_output([str(system), '--version'], text=True).startswith('Python 3.12.'):
        old = subprocess.run([str(system), str(root/'dayu-fins/build.py'), '--print-version'], capture_output=True, text=True)
        assert old.returncode != 0 and 'require Python 3.12' in old.stderr and 'Traceback' not in old.stderr
