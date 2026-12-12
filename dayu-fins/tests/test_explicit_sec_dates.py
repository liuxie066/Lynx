"""One-request SEC source-write boundary; synthetic inputs and real repositories."""
import io,json,os
from pathlib import Path
import pytest
from test_contract import call
from test_reaudit_regressions import snapshot,manifest_row_bytes

@pytest.fixture(autouse=True)
def isolated(monkeypatch,tmp_path):
    import socket
    monkeypatch.setattr(socket.socket,'connect',lambda *a,**kw:(_ for _ in ()).throw(AssertionError('Network forbidden')))
    monkeypatch.setenv('SEC_USER_AGENT','Synthetic Contact test@example.org')
    monkeypatch.delenv('SEC_USER_AGENT_FILE',raising=False)
    monkeypatch.setenv('EDGAR_LOCAL_DATA_DIR',str(tmp_path/'edgar'))

@pytest.mark.parametrize('forms',['sc13','default'])
@pytest.mark.parametrize('overwrite',[False,True])
@pytest.mark.parametrize('scenario',['outside','inside','implicit'])
def test_explicit_sec_dates_guard_before_source_write(tmp_path,capsys,monkeypatch,forms,overwrite,scenario):
    _exercise(tmp_path,capsys,monkeypatch,forms,overwrite,scenario)

def _exercise(tmp_path,capsys,monkeypatch,forms,overwrite,scenario):
    from dayu.fins.service_runtime import DefaultFinsRuntime
    from dayu.fins.domain.document_models import FilingCreateRequest,SourceHandle
    from dayu.fins.domain.enums import SourceKind
    from dayu.fins.downloaders.sec_downloader import SecDownloader,RemoteFileDescriptor,Sc13PartyRoles
    from dayu.fins.pipelines.sec_pipeline import SEC_PIPELINE_DOWNLOAD_VERSION
    from dayu.fins.storage.local_file_store import LocalFileStore
    runtime=DefaultFinsRuntime.create(workspace_root=tmp_path)
    old='0000000123-24-000001';inside='0000000123-25-000001';old_id='fil_'+old;inside_id='fil_'+inside
    company=tmp_path/'portfolio/ZZZZ'
    for doc,form,date in [(old_id,'SC 13G','2024-03-01'),('fil_other','10-Q','2024-05-01')]:
        stored=runtime.blob_repository.store_file(SourceHandle('ZZZZ',doc,'filing'),'report.htm',io.BytesIO(b'<html><p>Original financial source</p></html>'))
        version=SEC_PIPELINE_DOWNLOAD_VERSION if scenario=='reuse-failure' else 'older'
        runtime.source_repository.create_source_document(FilingCreateRequest('ZZZZ',doc,doc[4:],form,'report.htm',meta={'filing_date':date,'ingest_complete':True,'download_version':version,'source_fingerprint':'prior-fingerprint'},files=[stored]),SourceKind.FILING)
        index=company/'processed'/doc;index.mkdir(parents=True);(index/'index.bin').write_bytes(b'Original financial index')
    (company/'processed/manifest.json').write_text(json.dumps({'documents':[{'document_id':old_id,'source':'old financial index'}]}))
    material=company/'materials/mat_keep';material.mkdir(parents=True);(material/'source.bin').write_bytes(b'Keep material')
    before=snapshot(company)
    writes=[];original=LocalFileStore.put_object
    def record_put(self,key,data,**kwargs):writes.append(key);return original(self,key,data,**kwargs)
    monkeypatch.setattr(LocalFileStore,'put_object',record_put)
    async def resolve(self,ticker):return '1','Synthetic Company','0000000001'
    async def submissions(self,cik):
        rows=[('SC 13G','2024-03-01',old)]
        if scenario=='inside':rows.append(('SC 13G','2025-03-10',inside))
        if scenario=='reuse-failure':rows.append(('10-K','2025-03-10',inside))
        return {'tickers':['ZZZZ'],'filings':{'recent':{'form':[r[0] for r in rows],'filingDate':[r[1] for r in rows],'accessionNumber':[r[2] for r in rows],'primaryDocument':['report.htm']*len(rows)},'files':[]}}
    async def roles(self,**kw):return Sc13PartyRoles(filed_by_cik='2',subject_cik='1')
    async def browse(self,*a,**kw):return []
    transfers=[]
    async def listing(self,**kw):return [RemoteFileDescriptor('report.htm','https://synthetic.invalid/'+kw['accession_no_dash'],None,None,100)]
    def payload(url):
        transfers.append(url)
        if scenario=='reuse-failure' and inside.replace('-','') in url:raise RuntimeError('Synthetic sole in-window request failed')
        return b'<html><p>New remote financial source</p></html>'
    async def conditional(self,**kw):return 200,payload(kw['url'])
    async def unconditional(self,url):return payload(url)
    for name,fn in [('resolve_company',resolve),('fetch_submissions',submissions),('fetch_sc13_party_roles',roles),('fetch_browse_edgar_filenum',browse),('list_filing_files',listing),('_http_download_if_modified',conditional),('_http_download',unconditional)]:monkeypatch.setattr(SecDownloader,name,fn)
    args=['download','--workspace',str(tmp_path),'--ticker','ZZZZ','--no-process']
    if scenario!='implicit':args+=['--start','2025','--end','2025']
    if forms=='sc13':args+=['--forms','SC 13G']
    if overwrite:args+=['--overwrite']
    code,result,stderr=call(capsys,*args)
    after=snapshot(company)
    if scenario=='implicit':
        assert code==0,(result,stderr)
        assert any(old_id in key for key in writes)
        assert (company/'filings'/old_id/'report.htm').read_bytes()==b'<html><p>New remote financial source</p></html>'
    else:
        # Delegates to the real writer: zero old source requests is stronger than
        # restoring files after an unauthorized replacement.
        assert not any(old_id in key for key in writes),(writes,result)
        for path,data in before.items():
            if path in {'meta.json','filings/filing_manifest.json'}:continue
            assert after.get(path)==data,(path,result)
        for document,raw in manifest_row_bytes(before['filings/filing_manifest.json']).items():assert manifest_row_bytes(after['filings/filing_manifest.json'])[document]==raw
        if scenario=='inside':
            assert code==0,(result,stderr)
            assert any(inside_id in key for key in writes)
            assert (company/'filings'/inside_id/'report.htm').read_bytes()==b'<html><p>New remote financial source</p></html>'
        elif scenario=='outside':
            assert code==0 and not writes and not transfers,(result,writes,transfers)
            assert after['filings/filing_manifest.json']==before['filings/filing_manifest.json']
        else:
            # Observation only: do not turn this narrow write fix into a change
            # to success accounting or automatic PROCESS policy.
            print('REUSE_OBSERVATION='+json.dumps({'exit':code,'ok':result['ok'],'data':result.get('data'),'sourceWrites':writes}))
    assert 'process' not in (result.get('data') or {})


def test_explicit_sec_dates_observe_old_reuse_with_in_window_failure(tmp_path,capsys,monkeypatch):
    _exercise(tmp_path,capsys,monkeypatch,'default',False,'reuse-failure')
