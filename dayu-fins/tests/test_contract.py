import importlib.abc
import json
import logging
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import pytest
from dayu_fins import cli, models

@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    def blocked(*a, **kw):
        raise AssertionError('Network forbidden in tests')
    monkeypatch.setattr(socket.socket, 'connect', blocked)


def call(capsys, *args):
    code=cli.main(list(args)); captured=capsys.readouterr()
    return code, json.loads(captured.out), captured.err


def test_status_no_creation(tmp_path, capsys):
    ws=tmp_path/'absent'; before=set(tmp_path.rglob('*'))
    start=time.monotonic(); code,r,_=call(capsys,'status','--workspace',str(ws),'--models-dir',str(tmp_path/'models'))
    assert code==0 and not r['data']['workspace']['exists']
    assert set(tmp_path.rglob('*'))==before
    assert time.monotonic()-start<1


@pytest.mark.parametrize('secret',['','unconfigured@example.com','Jane\nx@example.org','x'*201,'您好'])
def test_sec_gate(tmp_path,capsys,monkeypatch,secret):
    monkeypatch.delenv('SEC_USER_AGENT_FILE',raising=False); monkeypatch.setenv('SEC_USER_AGENT',secret)
    code,r,_=call(capsys,'download','--workspace',str(tmp_path/'new'),'--ticker','AAPL')
    assert code==21 and r['error']['code']=='SEC_USER_AGENT_REQUIRED'
    assert not (tmp_path/'new').exists()


def test_sec_precedence_and_logs(tmp_path,capsys,monkeypatch):
    secret='Jane Test jane@example.org'; contact=tmp_path/'contact'; contact.write_text(secret);contact.chmod(0o600)
    monkeypatch.setenv('SEC_USER_AGENT','Environment person env@example.org')
    assert cli.sec_contact(str(contact))==secret
    def fake(a,s):
        assert s==secret
        logging.warning('ua=%s',s)
        print(s)
        raise RuntimeError(s)
    monkeypatch.setattr(cli,'dispatch',fake)
    code,r,err=call(capsys,'status','--sec-user-agent-file',str(contact))
    assert code==1 and secret not in json.dumps(r)+err and '[REDACTED]' in err


@pytest.mark.parametrize('ticker',['0700','600519'])
def test_light_preflight(tmp_path,capsys,monkeypatch,ticker):
    monkeypatch.setattr(cli,'available',lambda n:False)
    code,r,_=call(capsys,'download','--workspace',str(tmp_path/'new'),'--ticker',ticker)
    assert code==20 and not (tmp_path/'new').exists()


def test_full_missing_models(tmp_path,capsys):
    code,r,_=call(capsys,'download','--workspace',str(tmp_path/'new'),'--ticker','0700','--models-dir',str(tmp_path/'models'))
    assert code==22 and not (tmp_path/'new').exists()


@pytest.mark.parametrize('args',[['tools','call','delete','--workspace','.','--args','{}'],['status','--sec-user-agent','secret'],['invalid']])
def test_argument_errors(capsys,args):
    code,r,_=call(capsys,*args); assert code==2 and not r['ok']


def test_cache_isolation(tmp_path,monkeypatch):
    for key in ['HF_HUB_CACHE','HF_ASSETS_CACHE','HF_XET_CACHE','HUGGINGFACE_HUB_CACHE','HUGGINGFACE_ASSETS_CACHE','TRANSFORMERS_CACHE','TORCH_HOME','DOCLING_CACHE_DIR']:
        monkeypatch.setenv(key,str(tmp_path/'external'))
    before=dict(os.environ); target=tmp_path/'current';target.mkdir();target.chmod(0o555)
    for offline in [True,False]:
        with models.configure_isolated_model_env(target,offline=offline):
            assert os.environ['DOCLING_ARTIFACTS_PATH']==str(target)
            assert 'HUGGINGFACE_ASSETS_CACHE' not in os.environ
            assert not any(v==str(tmp_path/'external') for k,v in os.environ.items() if 'CACHE' in k)
            assert (os.environ.get('HF_HUB_OFFLINE')=='1')==offline
            if offline: assert not os.environ['HF_HOME'].startswith(str(target))
        assert dict(os.environ)==before
    assert list(target.iterdir())==[]


def test_verify_missing_no_network(tmp_path,capsys):
    code,r,_=call(capsys,'models','verify','--models-dir',str(tmp_path))
    assert code==22 and r['error']['code']=='MODELS_MISSING'


@pytest.fixture
def workspace(tmp_path):
    from docling_core.types.doc import DoclingDocument, DocItemLabel
    doc=DoclingDocument(name='Synthetic report')
    doc.add_text(label=DocItemLabel.TEXT,text='Revenue grew to 123 in synthetic annual results.')
    for ticker,name,kind,body in [('ZZZZ','report.htm','text/html','<html><body><h1>Item 1. Business</h1><p>Revenue grew to 123.</p><table><tr><th>Year</th><th>Revenue</th></tr><tr><td>2025</td><td>123</td></tr></table></body></html>'),('0700','report_docling.json','application/json',doc.model_dump_json())]:
        company=tmp_path/'portfolio'/ticker; folder=company/'filings'/'synthetic-2025';folder.mkdir(parents=True)
        (company/'meta.json').write_text(json.dumps(dict(company_id=ticker,company_name='Synthetic Test',ticker=ticker,market='HK' if ticker=='0700' else 'US',resolver_version='test',updated_at='2026-01-01')))
        (folder/name).write_text(body)
        (folder/'meta.json').write_text(json.dumps(dict(document_id='synthetic-2025',ingest_complete=True,form_type='ANNUAL' if ticker=='0700' else '10-K',fiscal_year=2025,fiscal_period='FY',primary_document=name,files=[dict(name=name,uri=f'local://{ticker}/filings/synthetic-2025/{name}',content_type=kind)])))
    return tmp_path


def test_real_tools_read_only(workspace,capsys):
    before={str(p):p.read_bytes() for p in workspace.rglob('*') if p.is_file()}
    for p in workspace.rglob('*'): p.chmod(0o555 if p.is_dir() else 0o444)
    workspace.chmod(0o555)
    for ticker in ['ZZZZ','0700']:
        base=dict(ticker=ticker,document_id='synthetic-2025')
        def invoke(name,args):
            code,r,err=call(capsys,'tools','call',name,'--workspace',str(workspace),'--args',json.dumps(args))
            assert code==0,(name,r,err)
            return r['data']
        invoke('list_documents',dict(ticker=ticker))
        sections=invoke('get_document_sections',base)
        invoke('search_document',dict(base,query='Revenue'))
        tables=invoke('list_tables',base)
        invoke('read_section',dict(base,ref=sections['sections'][0]['ref']))
        if tables['tables']:
            invoke('get_table',dict(base,table_ref=tables['tables'][0]['table_ref']))
        invoke('get_financial_statement',dict(base,statement_type='income_statement'))
        invoke('query_xbrl_facts',base)
        invoke('get_page_content',dict(base,page_no=1))
        # Tool refs are generated by the real processor, and invalid refs remain business/argument errors.
        for name,extra in [('read_section',dict(ref='invalid')),('get_table',dict(table_ref='invalid'))]:
            code,r,_=call(capsys,'tools','call',name,'--workspace',str(workspace),'--args',json.dumps(dict(base,**extra)))
            assert code in (0,2,30),(name,r)
    assert {str(p):p.read_bytes() for p in workspace.rglob('*') if p.is_file()}==before
    assert not (workspace/'.dayu').exists()


def test_tool_validation(workspace,capsys):
    for args,expected in [({'ticker':'ZZZZ','extra':1},2),({'ticker':'MISSING'},30)]:
        code,r,_=call(capsys,'tools','call','list_documents','--workspace',str(workspace),'--args',json.dumps(args))
        assert code==expected,r
    code,r,_=call(capsys,'tools','call','get_document_sections','--workspace',str(workspace),'--args',json.dumps(dict(ticker='ZZZZ',document_id='absent')))
    assert code==30,r


def test_light_import_blocker(tmp_path):
    script='''
import importlib.abc,sys,json
class Block(importlib.abc.MetaPathFinder):
 def find_spec(self,name,*args):
  if name.split('.')[0] in {'docling','torch','streamlit','fastapi','prompt_toolkit','playwright'}: raise AssertionError(name)
sys.meta_path.insert(0,Block())
from dayu_fins.cli import main
assert main(['tools','list'])==0
assert main(['template','--path-only'])==0
'''
    result=subprocess.run([sys.executable,'-B','-c',script],env=dict(os.environ,PYTHONPATH=str(Path(__file__).parents[1]/'src')),capture_output=True,text=True)
    assert result.returncode==0,result.stderr


@pytest.mark.parametrize('ticker',['0700','600519','ZZZZ'])
def test_rebuild_bypasses_network_preflight(tmp_path,capsys,monkeypatch,ticker):
    from dayu_fins import runtime
    monkeypatch.setattr(cli,'available',lambda n:False)
    monkeypatch.setattr(runtime,'execute',lambda a: {'rebuilt':True})
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker',ticker,'--rebuild')
    assert code==0 and r['data']['rebuilt']


def test_schema_matches_pinned_service():
    import inspect
    from dayu.fins.tools.service import FinsToolService
    for tool in cli.TOOL_SCHEMAS:
        signature=inspect.signature(getattr(FinsToolService,tool['name']))
        assert set(tool['parameters'])==set(signature.parameters)-{'self'}
        for name,param in tool['parameters'].items():
            assert param['required']==(signature.parameters[name].default is inspect.Parameter.empty)


def test_download_partial_and_all_failure(tmp_path,monkeypatch):
    from dayu_fins import runtime
    from dayu.fins.service_runtime import DefaultFinsRuntime
    from dayu.contracts.fins import DownloadResultData, DownloadSummary, FinsResult, FinsCommandName
    from argparse import Namespace
    args=Namespace(command='download',workspace=str(tmp_path),ticker='ZZZZ',forms=[],start=None,end=None,overwrite=False,rebuild=False,no_process=True)
    class Fake:
        def execute(self,command):
            return FinsResult(FinsCommandName.DOWNLOAD,DownloadResultData(pipeline='test',status='partial',ticker='ZZZZ',summary=summary))
    monkeypatch.setattr(DefaultFinsRuntime,'create',lambda **kw:Fake())
    summary=DownloadSummary(total=2,downloaded=1,skipped=0,failed=1)
    assert runtime.execute(args)['partialFailure']
    summary=DownloadSummary(total=2,downloaded=0,skipped=0,failed=2)
    from dayu_fins.errors import FinsError
    with pytest.raises(FinsError) as error:runtime.execute(args)
    assert error.value.status==40


def test_json_redaction_preserves_envelope(capsys,monkeypatch):
    secret='Jane "Example" jane@example.org'
    monkeypatch.setenv('SEC_USER_AGENT',secret)
    monkeypatch.setattr(cli,'dispatch',lambda a,s:{'contact':secret,'log':'ua='+secret,'number':1})
    code,r,_=call(capsys,'status')
    assert code==0 and r['data']['number']==1
    assert secret not in json.dumps(r) and r['data']['contact']=='[REDACTED]'


def test_managed_paths_and_private_fallback(tmp_path,monkeypatch):
    executable=tmp_path/'plugins/dayu-filings/current/python/bin/python3'
    executable.parent.mkdir(parents=True);executable.touch()
    monkeypatch.setattr(sys,'executable',str(executable))
    monkeypatch.delenv('SEC_USER_AGENT_FILE',raising=False)
    monkeypatch.delenv('SEC_USER_AGENT',raising=False)
    monkeypatch.delenv('DAYU_MODELS_DIR',raising=False)
    contact=tmp_path/'plugins/dayu-filings/sec-user-agent'
    contact.write_text('Synthetic Contact test@example.org');contact.chmod(0o600)
    assert cli.managed_data_dir()==tmp_path
    assert cli.sec_contact(None)=='Synthetic Contact test@example.org'
    assert cli.model_path(None)==tmp_path/'models/dayu-filings/current'


def test_sec_file_allows_download_gate(tmp_path,capsys,monkeypatch):
    from dayu_fins import runtime
    contact=tmp_path/'contact';contact.write_text('Synthetic Contact test@example.org');contact.chmod(0o600)
    def fake(args):
        assert os.environ['SEC_USER_AGENT']==contact.read_text()
        return {'gatePassed':True}
    monkeypatch.setattr(runtime,'execute',fake)
    code,r,_=call(capsys,'download','--ticker','ZZZZ','--workspace',str(tmp_path),'--sec-user-agent-file',str(contact))
    assert code==0 and r['data']['gatePassed']
