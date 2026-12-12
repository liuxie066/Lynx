import asyncio
import json
import os
from pathlib import Path
from types import SimpleNamespace
import pytest
from dayu_fins import cli, runtime
from test_contract import call, workspace
from dayu.contracts.fins import (DownloadResultData, DownloadSummary, DownloadFilingResultItem,
    DownloadFilingResultStatus as DS, ProcessResultData, ProcessSummary, ProcessDocumentResultItem, FinsResult, FinsCommandName as C)
from dayu.fins.service_runtime import DefaultFinsRuntime

@pytest.fixture(autouse=True)
def offline(monkeypatch):
    import socket
    monkeypatch.setattr(socket.socket,'connect',lambda *a,**kw:(_ for _ in ()).throw(AssertionError('No network')))
    monkeypatch.setenv('SEC_USER_AGENT','Synthetic Contact test@example.org')
    monkeypatch.delenv('SEC_USER_AGENT_FILE',raising=False)

def install_runtime(monkeypatch,download=None,process=None,hook=None):
    commands=[]
    class Fake:
        def execute(self,command):
            commands.append(command)
            if hook:hook(command)
            return FinsResult(command.name,download if command.name==C.DOWNLOAD else process)
    monkeypatch.setattr(DefaultFinsRuntime,'create',lambda **kw:Fake())
    return commands

def downloaded(ids=(),status='ok',failed=0):
    return DownloadResultData(pipeline='test',status=status,ticker='ZZZZ',
        filings=tuple(DownloadFilingResultItem(document_id=i,status=DS.DOWNLOADED) for i in ids),
        summary=DownloadSummary(len(ids)+failed,len(ids),0,failed))
def processed(failed=0,success=0,material_failed=0):
    return ProcessResultData(pipeline='test',status='ok',ticker='ZZZZ',
        filings=tuple([ProcessDocumentResultItem('bad','failed')] if failed else []),
        filing_summary=ProcessSummary(failed+success,success,0,failed),
        material_summary=ProcessSummary(material_failed,0,0,material_failed))

@pytest.mark.parametrize('ids',[(),('requested-2025',)])
def test_astra02_auto_process_is_scoped_and_empty_download_never_clears(tmp_path,capsys,monkeypatch,ids):
    protected=tmp_path/'processed/other-2024';protected.parent.mkdir();protected.write_bytes(b'old index')
    material=tmp_path/'processed/material';material.write_bytes(b'old material')
    def mutation(command):
        if command.name==C.PROCESS and command.payload.overwrite and not command.payload.document_ids:
            protected.unlink();material.unlink()
    commands=install_runtime(monkeypatch,downloaded(ids),processed(success=1),mutation)
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker','ZZZZ','--overwrite','--forms','10-K','--start','2025')
    assert code==0
    targets=[c.payload.document_ids for c in commands if c.name==C.PROCESS]
    assert targets==([ids] if ids else [])
    assert protected.read_bytes()==b'old index' and material.read_bytes()==b'old material'

@pytest.mark.parametrize('text',['',',',' , , '])
def test_astra02_explicit_empty_ids_rejected_before_runtime(tmp_path,capsys,monkeypatch,text):
    commands=install_runtime(monkeypatch,process=processed())
    code,r,_=call(capsys,'process','--workspace',str(tmp_path),'--ticker','ZZZZ','--document-ids',text,'--overwrite')
    assert code==2 and not commands

@pytest.mark.parametrize('status',['failed','error'])
@pytest.mark.parametrize('ticker',['0700','600519'])
def test_astra03_failed_pipeline_zero_counts_is_not_success(tmp_path,capsys,monkeypatch,status,ticker):
    from dataclasses import replace
    commands=install_runtime(monkeypatch,replace(downloaded(status=status),ticker=ticker),processed())
    # Rebuild can fail before emitting a document, and needs no PDF/network preflight.
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker',ticker,'--rebuild')
    assert code==40 and not r['ok']
    assert [c.name for c in commands]==[C.DOWNLOAD]

@pytest.mark.parametrize('command',['process','download'])
@pytest.mark.parametrize('success,failed,material_failed,expected',[(0,1,0,30),(1,1,0,0),(0,0,1,30),(0,0,0,0)])
def test_astra07_process_failures_reach_envelope(tmp_path,capsys,monkeypatch,command,success,failed,material_failed,expected):
    install_runtime(monkeypatch,downloaded(('requested',)),processed(failed,success,material_failed))
    args=[command,'--workspace',str(tmp_path),'--ticker','ZZZZ']
    if command=='process':args+=['--document-ids','requested']
    code,r,_=call(capsys,*args)
    assert code==expected and r['ok']==(expected==0)
    if expected==0:assert r['data']['partialFailure']==bool(failed+material_failed)
    else:assert r['error']['code']=='TOOL_ERROR' and r['data'] is not None

@pytest.mark.parametrize('secret',['a','data','light','arm64','Jane "Example" jane@example.org'])
def test_astra05_contacts_do_not_rewrite_protocol_or_financial_content(tmp_path,capsys,monkeypatch,secret):
    monkeypatch.setenv('SEC_USER_AGENT',secret)
    code,r,_=call(capsys,'status','--workspace',str(tmp_path))
    assert code==0 and r['command']=='status' and r['data']['arch']=='arm64' and r['data']['tier']=='full'
    original='A financial narrative with data, a table, light and arm64; ua= is source text.'
    def fake(a,s):return {'content':original,'message':secret,'code':'data','contact':secret,'log':'ua='+secret}
    monkeypatch.setattr(cli,'dispatch',fake)
    code,r,_=call(capsys,'status')
    assert code==0 and r['data']['content']==original and r['data']['code']=='data'
    assert r['data']['message']=='[REDACTED]' and r['data']['contact']=='[REDACTED]'

@pytest.mark.parametrize('tool,args',[
 ('list_tables',{'ticker':'ZZZZ','document_id':'synthetic-2025','financial_only':'false'}),
 ('list_tables',{'ticker':'ZZZZ','document_id':'synthetic-2025','financial_only':None}),
 ('get_page_content',{'ticker':'ZZZZ','document_id':'synthetic-2025','page_no':True}),
 ('list_documents',{'ticker':'ZZZZ','fiscal_years':[True]}),
 ('list_documents',{'ticker':'ZZZZ','fiscal_years':['2025']}),
 ('list_documents',{'ticker':['ZZZZ']}),
])
def test_astra08_bad_json_types_rejected(workspace,capsys,tool,args):
    code,r,_=call(capsys,'tools','call',tool,'--workspace',str(workspace),'--args',json.dumps(args))
    assert code==2 and r['error']['code']=='INVALID_ARGS'

@pytest.mark.parametrize('value',[False,True])
def test_astra08_real_booleans_and_optional_null_accepted(workspace,capsys,value):
    code,r,_=call(capsys,'tools','call','list_tables','--workspace',str(workspace),'--args',json.dumps(dict(ticker='ZZZZ',document_id='synthetic-2025',financial_only=value,within_section_ref=None)))
    assert code==0


def distribution_under_test():
    from dayu_fins import __version__
    import hashlib
    selected=os.environ.get('DAYU_FINS_DIST')
    assert selected, 'Set DAYU_FINS_DIST to this build output for package integration'
    dist=Path(selected).resolve()
    manifest=dist/f'dayu-fins-{__version__}-manifest.json'
    assert manifest.is_file(),f'Missing current distribution manifest: {manifest}'
    data=json.loads(manifest.read_text())
    assert data['version']==__version__ and set(data['tiers'])=={'light','full'},manifest
    def check(path,expected):
        assert path.is_file(),f'Missing required current-build input: {path}'
        assert hashlib.file_digest(path.open('rb'),'sha256').hexdigest()==expected,path
    check(manifest,Path(str(manifest)+'.sha256').read_text().split()[0])
    source=Path(__file__).resolve().parents[1]/'src/dayu_fins'
    lock=json.loads((Path(__file__).resolve().parents[1]/'runtime-lock.json').read_text())
    for tier,asset in data['tiers'].items():
        assert asset['fileName']==f'dayu-fins-{__version__}-macos-arm64-{tier}.tar.gz'
        archive=dist/asset['fileName'];check(archive,asset['sha256'])
        assert archive.stat().st_size==asset['bytes']
        assert Path(str(archive)+'.sha256').read_text().split()[0]==asset['sha256']
        package=dist/f'smoke-{tier}'
        assert json.loads((package/'manifest.json').read_text())['version']==__version__
        site=package/'python/lib/python3.12/site-packages'
        provenance=site/'dayu_agent-0.1.4.dist-info/direct_url.json'
        assert provenance.is_file(),f'Missing required provenance: {provenance}'
        origin=json.loads(provenance.read_text())
        assert origin=={'url':lock['dayuUrl'],'archive_info':{'hashes':{'sha256':lock['dayuSha256']}}},provenance
        for file in site.glob('*.dist-info/direct_url.json'):assert not json.loads(file.read_text())['url'].startswith('file:'),file
        for file in source.glob('*.py'):
            assert (site/'dayu_fins'/file.name).read_bytes()==file.read_bytes(),f'Stale adapter: {package}/{file.name}'
    return dist


@pytest.mark.skipif(os.environ.get('LYNX_DAYU_INTEGRATION')!='1',reason='Package integration requires explicit LYNX_DAYU_INTEGRATION=1 and DAYU_FINS_DIST')
def test_astra09_real_package_provenance_has_no_local_origin():
    distribution_under_test()


def test_astra10_real_sec_retry_exhaustion_maps_to_network(tmp_path,capsys,monkeypatch):
    import httpx
    from dayu.fins.downloaders.sec_downloader import SecDownloader
    attempts=[]
    class Client:
        async def get(self,**kw):attempts.append(1);raise httpx.ConnectError('synthetic offline failure')
    async def noop(*a):pass
    downloader=SecDownloader.__new__(SecDownloader)
    downloader._client=Client();downloader._max_retries=2;downloader._request_timeout_seconds=1
    monkeypatch.setattr(downloader,'_build_headers',lambda:{})
    monkeypatch.setattr(downloader,'_rate_limit',noop);monkeypatch.setattr(downloader,'_retry_backoff',noop)
    def hook(command):asyncio.run(downloader._http_get_json('https://www.sec.gov/files/company_tickers.json'))
    install_runtime(monkeypatch,hook=hook)
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker','ZZZZ')
    assert len(attempts)==2 and code==40 and r['error']['code']=='NETWORK_ERROR'
    def other(command):raise RuntimeError('unrelated local bug')
    install_runtime(monkeypatch,hook=other)
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker','ZZZZ')
    assert code==1 and r['error']['code']=='INTERNAL_ERROR'

@pytest.mark.parametrize('matched',[False,True])
def test_astra02_real_processing_preserves_other_period_and_material(workspace,capsys,monkeypatch,matched):
    import shutil,types
    company=workspace/'portfolio/ZZZZ'
    other=company/'filings/other-2024';shutil.copytree(company/'filings/synthetic-2025',other)
    meta=json.loads((other/'meta.json').read_text());meta.update(document_id='other-2024',fiscal_year=2024)
    for file in meta['files']:file['uri']=file['uri'].replace('synthetic-2025','other-2024')
    (other/'meta.json').write_text(json.dumps(meta))
    for name in ['other-2024','unrelated-material']:
        target=company/'processed'/name;target.mkdir(parents=True);(target/'old-index.bin').write_bytes(b'Keep exactly these prior bytes')
    def snapshot():return {str(p.relative_to(company)):p.read_bytes() for folder in [other,company/'processed/other-2024',company/'processed/unrelated-material'] for p in folder.rglob('*') if p.is_file()}
    before=snapshot()
    original=DefaultFinsRuntime.execute
    def boundary(self,command,**kw):
        if command.name==C.DOWNLOAD:return FinsResult(C.DOWNLOAD,downloaded(('synthetic-2025',) if matched else ()))
        return original(self,command,**kw)
    monkeypatch.setattr(DefaultFinsRuntime,'execute',boundary)
    if os.environ.get('ASTRA_RUNTIME_SOURCE'):
        legacy=types.ModuleType('dayu_fins.legacy_runtime');legacy.__package__='dayu_fins'
        source=Path(os.environ['ASTRA_RUNTIME_SOURCE']);exec(compile(source.read_text(),str(source),'exec'),legacy.__dict__)
        monkeypatch.setattr(runtime,'execute',legacy.execute)
    code,r,err=call(capsys,'download','--workspace',str(workspace),'--ticker','ZZZZ','--forms','10-K','--start','2025','--overwrite')
    assert snapshot()==before,(r,err)
    assert code==0

def test_astra07_real_invalid_source_is_processing_failure(workspace,capsys,monkeypatch):
    import types
    (workspace/'portfolio/0700/filings/synthetic-2025/report_docling.json').write_text('invalid synthetic JSON')
    if os.environ.get('ASTRA_RUNTIME_SOURCE'):
        source=Path(os.environ['ASTRA_RUNTIME_SOURCE']);legacy=types.ModuleType('dayu_fins.legacy_runtime');legacy.__package__='dayu_fins'
        exec(compile(source.read_text(),str(source),'exec'),legacy.__dict__);monkeypatch.setattr(runtime,'execute',legacy.execute)
    code,r,_=call(capsys,'process','--workspace',str(workspace),'--ticker','0700','--document-ids','synthetic-2025','--overwrite')
    assert code==30 and not r['ok'] and r['data']['filing_summary']['failed']==1
