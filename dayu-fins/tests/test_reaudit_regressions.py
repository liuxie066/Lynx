"""Astra F01–F06: synthetic workspaces, remote input only, no daily data."""
import json,os,subprocess,sys
from pathlib import Path
import pytest
from test_contract import call,workspace
from test_astra_regressions import install_runtime,processed
from dayu_fins import cli

@pytest.fixture(autouse=True)
def offline(monkeypatch,tmp_path):
    import socket
    monkeypatch.setattr(socket.socket,'connect',lambda *a,**kw:(_ for _ in ()).throw(AssertionError('No network')))
    monkeypatch.setenv('SEC_USER_AGENT','Synthetic Test test@example.org')
    monkeypatch.delenv('SEC_USER_AGENT_FILE',raising=False)
    monkeypatch.setenv('EDGAR_LOCAL_DATA_DIR',str(tmp_path/'edgar-test-cache'))

def snapshot(path):return {str(p.relative_to(path)):p.read_bytes() for p in path.rglob('*') if p.is_file()}

def manifest_row_bytes(payload):
    text=payload.decode();position=text.index('[',text.index('"documents"'))+1;rows={}
    while True:
        while text[position] in ' \n\r\t,':position+=1
        if text[position]==']':return rows
        row,end=json.JSONDecoder().raw_decode(text,position)
        rows[row['document_id']]=text[position:end].encode();position=end

@pytest.mark.parametrize('overwrite',[False,True])
@pytest.mark.parametrize('no_process',[False,True])
@pytest.mark.parametrize('remote',['empty','hit','fail'])
@pytest.mark.parametrize('existing_target',[False,True])
def test_f01_real_sec_download_preserves_non_targets(workspace,capsys,monkeypatch,overwrite,no_process,remote,existing_target):
    from dayu.fins.service_runtime import DefaultFinsRuntime
    from dayu.fins.downloaders.sec_downloader import SecDownloader,RemoteFileDescriptor
    from dayu.fins.domain.document_models import FilingCreateRequest,SourceHandle
    from dayu.fins.domain.enums import SourceKind
    from dayu.contracts.fins import FinsCommand,FinsCommandName,ProcessCommandPayload
    import io
    runtime=DefaultFinsRuntime.create(workspace_root=workspace)
    ticker='ZZZZ';company=workspace/'portfolio'/ticker
    # Seed actual source + manifest repositories, not merely similarly named directories.
    target_id='fil_0000000123-25-000001'
    seeds=[('fil_2024','10-K',2024),('fil_Q','10-Q',2025)]
    if existing_target:seeds.append((target_id,'10-K',2025))
    for doc,form,year in seeds:
        handle=SourceHandle(ticker,doc,'filing')
        stored=runtime.blob_repository.store_file(handle,'report.htm',io.BytesIO(b'<html><p>Preserve prior financial report</p></html>'))
        runtime.source_repository.create_source_document(FilingCreateRequest(ticker,doc,doc[4:],form,'report.htm',meta={'filing_date':f'{year}-03-01','fiscal_year':year,'ingest_complete':True},files=[stored]),SourceKind.FILING)
        target=company/'processed'/doc;target.mkdir(parents=True,exist_ok=True);(target/'index.bin').write_bytes(b'prior index bytes')
    prior=runtime.execute(FinsCommand(FinsCommandName.PROCESS,ProcessCommandPayload(ticker=ticker,document_ids=tuple(item[0] for item in seeds)))).data
    assert prior.filing_summary.processed==len(seeds)
    materials=company/'materials/mat_prior';materials.mkdir(parents=True);(materials/'source.bin').write_bytes(b'prior material source')
    material_index=company/'processed/mat_prior';material_index.mkdir(parents=True);(material_index/'index.bin').write_bytes(b'prior material index')
    before=snapshot(company)
    manifest_path=company/'filings/filing_manifest.json';manifest_before=json.loads(manifest_path.read_text())
    async def resolve(self,ticker):return '123','Synthetic Test','0000000123'
    async def submissions(self,cik):
        records=[] if remote=='empty' else ['0000000123-25-000001']
        return {'tickers':['ZZZZ'],'filings':{'recent':{'form':['10-K']*len(records),'filingDate':['2025-03-01']*len(records),'reportDate':['2024-12-31']*len(records),'accessionNumber':records,'primaryDocument':['report.htm']*len(records)},'files':[]}}
    async def listing(self,**kw):return [RemoteFileDescriptor('report.htm','https://synthetic.invalid/report.htm',None,None,200)]
    transfers=[]
    def body():
        if remote=='fail':raise RuntimeError('Synthetic remote failure')
        return b'<html><body><h1>Item 1. Business</h1><p>Revenue 123</p></body></html>'
    async def conditional(self,**kw):transfers.append('conditional');return 200,body()
    async def fetch(self,url):transfers.append('overwrite');return body()
    monkeypatch.setattr(SecDownloader,'resolve_company',resolve);monkeypatch.setattr(SecDownloader,'fetch_submissions',submissions)
    monkeypatch.setattr(SecDownloader,'list_filing_files',listing);monkeypatch.setattr(SecDownloader,'_http_download_if_modified',conditional);monkeypatch.setattr(SecDownloader,'_http_download',fetch)
    args=['download','--workspace',str(workspace),'--ticker',ticker,'--forms','10-K','--start','2025','--end','2025']
    if overwrite:args+=['--overwrite']
    if no_process:args+=['--no-process']
    code,r,err=call(capsys,*args)
    after=snapshot(company)
    # Company metadata and the target entry may change. Every non-target document byte may not.
    for path,data in before.items():
        if path in {'meta.json','filings/filing_manifest.json','processed/manifest.json'}:continue
        if remote!='empty' and any(path.startswith(folder+'/'+target_id+'/') for folder in ['filings','processed']):continue
        assert after.get(path)==data,(path,r,err)
    after_manifest=json.loads(manifest_path.read_text())
    for row in manifest_before['documents']:
        if remote!='empty' and row['document_id']==target_id:continue
        assert row in after_manifest['documents'],(row,after_manifest)
    old_index=json.loads(before['processed/manifest.json'])
    new_index=json.loads(after['processed/manifest.json'])
    for row in old_index['documents']:
        if remote!='empty' and row['document_id']==target_id:continue
        assert row in new_index['documents']
    for path in ['filings/filing_manifest.json','processed/manifest.json']:
        for document,raw in manifest_row_bytes(before[path]).items():
            if remote!='empty' and document==target_id:continue
            assert manifest_row_bytes(after[path])[document]==raw
    if remote!='hit':
        assert manifest_path.read_bytes()==before['filings/filing_manifest.json']
        assert after['processed/manifest.json']==before['processed/manifest.json']
    assert code==(40 if remote=='fail' else 0),(r,err)
    assert transfers==([] if remote=='empty' else ['overwrite' if overwrite else 'conditional'])
    if remote=='hit':
        assert (company/'filings'/target_id/'report.htm').read_bytes()==body()
        assert r['data']['download']['summary']['downloaded']==1,(r,err)
        if not no_process:assert r['data']['process']['filing_summary']['processed']==1,(r,err)

@pytest.mark.parametrize('mode',['empty-home','shared-cache','denied-home'])
@pytest.mark.parametrize('backend',['source',pytest.param('light',marks=pytest.mark.skipif(os.environ.get('LYNX_DAYU_INTEGRATION')!='1',reason='Explicit package integration')),pytest.param('full',marks=pytest.mark.skipif(os.environ.get('LYNX_DAYU_INTEGRATION')!='1',reason='Explicit package integration'))])
def test_f02_first_import_never_touches_host_edgar_cache(workspace,tmp_path_factory,mode,backend):
    host=tmp_path_factory.mktemp('synthetic-host')
    home=host/'synthetic-home';home.mkdir();shared=host/'shared-edgar';shared.mkdir()
    (shared/'sentinel').write_bytes(b'Keep shared cache');(shared/'_tcache').mkdir();(shared/'_tcache/stale').write_bytes(b'Keep migration victim')
    home_before=snapshot(home);shared_before=snapshot(shared)
    # Deny all writes into host HOME/cache via OS sandbox. Only isolated TMPDIR is writable.
    temp=host/'disposable';temp.mkdir()
    if mode=='denied-home':home.chmod(0o555)
    env={'PATH':os.environ['PATH'],'HOME':str(home),'TMPDIR':str(temp),'PYTHONPATH':str(Path('dayu-fins/src').resolve())}
    if mode=='shared-cache':env['EDGAR_LOCAL_DATA_DIR']=str(shared)
    profile=f'(version 1)(allow default)(deny network*)(deny file-write* (subpath "{home}") (subpath "{shared}") (subpath "{workspace}"))'
    script='''import os,sys,json
attempts=[]
protected=[os.environ['HOME'],sys.argv[1]]
def audit(event,args):
    if event not in {'os.mkdir','os.remove','os.rmdir','os.rename','shutil.rmtree','open'}:return
    if event=='open' and not ((isinstance(args[1],str) and any(x in args[1] for x in 'wax+')) or (isinstance(args[2],int) and args[2] & (os.O_WRONLY|os.O_RDWR|os.O_CREAT))):return
    if args and isinstance(args[0],(str,bytes)) and any(os.fsdecode(args[0]).startswith(p+'/') or os.fsdecode(args[0])==p for p in protected):attempts.append([event,os.fsdecode(args[0])])
sys.addaudithook(audit)
from dayu_fins.cli import main
code=main(['tools','call','list_documents','--workspace',sys.argv[2],'--args','{"ticker":"ZZZZ"}'])
print('HOST_WRITES='+json.dumps(attempts),file=sys.stderr)
sys.exit(code)
'''
    interpreter=[sys.executable,'-B'] if backend=='source' else [str(Path(os.environ['DAYU_FINS_DIST']).resolve()/f'smoke-{backend}/python/bin/python3'),'-I','-B']
    p=subprocess.run(['/usr/bin/sandbox-exec','-p',profile,*interpreter,'-c',script,str(shared),str(workspace)],env=env,capture_output=True,text=True)
    assert p.returncode==0,(p.stdout,p.stderr)
    assert json.loads(p.stdout)['ok']
    assert snapshot(home)==home_before and snapshot(shared)==shared_before
    assert 'HOST_WRITES=[]' in p.stderr,p.stderr
    assert list(temp.iterdir())==[]

@pytest.mark.parametrize('kind,expected',[('empty',0),('missing-fail',40),('reused-fail',0),('downloaded-fail',0),('filtered-fail',40)])
def test_f03_placeholder_is_not_usable_success(tmp_path,capsys,monkeypatch,kind,expected):
    from dayu.fins.service_runtime import _build_download_result_data
    filings=[]
    if kind!='empty':
        filings=[{'document_id':'','status':'skipped','skip_reason':'candidate_not_found'}, {'document_id':'fil_bad','status':'failed'}]
        if kind=='reused-fail':filings[0].update(document_id='fil_good',skip_reason='already_downloaded')
        if kind=='downloaded-fail':filings[0].update(document_id='fil_good',status='downloaded',skip_reason=None)
        if kind=='filtered-fail':filings[0].update(document_id='fil_rejected',skip_reason='6k_filtered')
    summary={'total':len(filings),'downloaded':int(kind=='downloaded-fail'),'skipped':int(kind not in ['empty','downloaded-fail']),'failed':int(kind!='empty')}
    result=_build_download_result_data({'pipeline':'cn','status':'ok','ticker':'0700','filings':filings,'summary':summary})
    commands=install_runtime(monkeypatch,result,processed(success=1))
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker','0700','--rebuild')
    assert code==expected,(r,commands)
    if expected==40:assert not r['ok'] and len(commands)==1
    elif kind!='empty':assert r['data']['partialFailure'] and r['data']['process']['filing_summary']['processed']==1

@pytest.mark.parametrize('case',['unset','missing','wrong-version','future-version','stale-source','missing-provenance'])
def test_f06_integration_requires_selected_current_distribution(tmp_path,monkeypatch,case):
    from test_astra_regressions import distribution_under_test
    from dayu_fins import __version__
    import dayu_fins,hashlib,shutil
    if case=='unset':
        monkeypatch.delenv('DAYU_FINS_DIST',raising=False)
        with pytest.raises(AssertionError,match='DAYU_FINS_DIST'):distribution_under_test()
        return
    monkeypatch.setenv('DAYU_FINS_DIST',str(tmp_path))
    if case=='missing':
        with pytest.raises(AssertionError,match=str(tmp_path)):distribution_under_test()
        return
    version='9.8.7' if case=='future-version' else __version__
    if case=='future-version':monkeypatch.setattr(dayu_fins,'__version__',version)
    manifest=tmp_path/f'dayu-fins-{version}-manifest.json'
    data={'version':'wrong' if case=='wrong-version' else version,'tiers':{}}
    source=Path(__file__).resolve().parents[1]/'src/dayu_fins'
    lock=json.loads((Path(__file__).resolve().parents[1]/'runtime-lock.json').read_text())
    for tier in ['light','full']:
        archive=tmp_path/f'dayu-fins-{version}-macos-arm64-{tier}.tar.gz';archive.write_bytes(b'Synthetic archive receipt')
        digest=hashlib.sha256(archive.read_bytes()).hexdigest();Path(str(archive)+'.sha256').write_text(digest+'  '+archive.name+'\n')
        data['tiers'][tier]={'fileName':archive.name,'sha256':digest,'bytes':archive.stat().st_size}
        package=tmp_path/f'smoke-{tier}';site=package/'python/lib/python3.12/site-packages';site.mkdir(parents=True)
        (package/'manifest.json').write_text(json.dumps({'version':version}))
        shutil.copytree(source,site/'dayu_fins')
        origin=site/'dayu_agent-0.1.4.dist-info/direct_url.json';origin.parent.mkdir()
        origin.write_text(json.dumps({'url':lock['dayuUrl'],'archive_info':{'hashes':{'sha256':lock['dayuSha256']}}}))
        if case=='missing-provenance':origin.unlink()
        if case=='stale-source':(site/'dayu_fins/runtime.py').write_text('Previous build adapter')
    manifest.write_text(json.dumps(data));Path(str(manifest)+'.sha256').write_text(hashlib.sha256(manifest.read_bytes()).hexdigest()+'  '+manifest.name+'\n')
    if case=='future-version':assert distribution_under_test()==tmp_path
    else:
        with pytest.raises(AssertionError):distribution_under_test()

@pytest.mark.parametrize('ticker,provider',[('0700','hkexnews'),('600519','cninfo')])
@pytest.mark.parametrize('overwrite',[False,True])
@pytest.mark.parametrize('remote',['empty','fail'])
def test_f01_real_cn_hk_download_preserves_sources(tmp_path,monkeypatch,ticker,provider,overwrite,remote):
    from argparse import Namespace
    from dayu_fins import runtime as adapter
    from dayu_fins.errors import FinsError
    from dayu.fins.service_runtime import DefaultFinsRuntime
    from dayu.fins.domain.document_models import FilingCreateRequest,SourceHandle
    from dayu.fins.domain.enums import SourceKind
    from dayu.fins.pipelines.cn_download_models import CnCompanyProfile,CnReportCandidate
    from dayu.fins.downloaders.cninfo_downloader import CninfoDiscoveryClient
    from dayu.fins.downloaders.hkexnews_downloader import HkexnewsDiscoveryClient
    import io
    runtime=DefaultFinsRuntime.create(workspace_root=tmp_path)
    file=runtime.blob_repository.store_file(SourceHandle(ticker,'fil_old','filing'),'prior.htm',io.BytesIO(b'Keep old source'))
    runtime.source_repository.create_source_document(FilingCreateRequest(ticker,'fil_old','old','ANNUAL','prior.htm',meta={'fiscal_year':2024,'ingest_complete':True},files=[file]),SourceKind.FILING)
    company=tmp_path/'portfolio'/ticker;before=snapshot(company)
    cls=HkexnewsDiscoveryClient if provider=='hkexnews' else CninfoDiscoveryClient
    def profile(self,query):return CnCompanyProfile(provider,'HKEX:1' if provider=='hkexnews' else 'CNINFO:1','Synthetic Company',ticker)
    def candidates(self,query,profile):return () if remote=='empty' else (CnReportCandidate(provider,'synthetic-id','https://synthetic.invalid/report.pdf','2025 annual','zh','2025-03-01',2024,'FY',False,None,None,None),)
    def download(self,*a,**kw):raise RuntimeError('Synthetic remote PDF failure')
    monkeypatch.setattr(cls,'resolve_company',profile);monkeypatch.setattr(cls,'list_report_candidates',candidates);monkeypatch.setattr(cls,'download_report_pdf',download)
    args=Namespace(command='download',workspace=str(tmp_path),ticker=ticker,forms=['FY'],start='2025',end='2025',overwrite=overwrite,rebuild=False,no_process=True)
    try:result=adapter.execute(args);code=0
    except FinsError as error:code=error.status
    after=snapshot(company)
    for path,data in before.items():
        if path not in {'meta.json','filings/filing_manifest.json'}:assert after.get(path)==data,(path,code)
    old=json.loads(before['filings/filing_manifest.json'])
    new=json.loads(after['filings/filing_manifest.json'])
    for row in old['documents']:assert row in new['documents']
    for document,raw in manifest_row_bytes(before['filings/filing_manifest.json']).items():
        assert manifest_row_bytes(after['filings/filing_manifest.json'])[document]==raw
    if remote=='empty':assert after['filings/filing_manifest.json']==before['filings/filing_manifest.json']
    assert code==(40 if remote=='fail' else 0)

@pytest.mark.parametrize('downloaded,reused,expected',[(0,0,40),(1,0,0),(0,1,0)])
def test_f03_summary_only_requires_explicit_usable_count(tmp_path,capsys,monkeypatch,downloaded,reused,expected):
    from dayu.contracts.fins import DownloadResultData,DownloadSummary
    result=DownloadResultData(pipeline='cn',status='ok',ticker='0700',summary=DownloadSummary(total=2,downloaded=downloaded,skipped=1,failed=1,reused_downloads=reused))
    commands=install_runtime(monkeypatch,result,processed())
    code,r,_=call(capsys,'download','--workspace',str(tmp_path),'--ticker','0700','--rebuild')
    assert code==expected and len(commands)==1
    if code==0:assert r['data']['partialFailure']
