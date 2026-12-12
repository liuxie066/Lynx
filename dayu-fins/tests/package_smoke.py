"""Run against extracted standalone packages and a synthetic fixture, never user data."""
import json
import os
from pathlib import Path
import subprocess
import sys

package, workspace = map(lambda p:Path(p).resolve(),sys.argv[1:3])
launcher = package/'bin/dayu-fins'
env={'PATH':'/usr/bin:/bin'}
if len(sys.argv) == 4: env['SEC_USER_AGENT_FILE'] = str(Path(sys.argv[3]).resolve())
records=[]
def invoke(name,args):
    command=[str(launcher),'tools','call',name,'--workspace',str(workspace),'--args',json.dumps(args)]
    p=subprocess.run(command,env=env,capture_output=True,text=True)
    result=json.loads(p.stdout)
    assert p.returncode==0,(command,p.stdout,p.stderr)
    records.append(dict(tool=name,ticker=args['ticker'],ok=result['ok']))
    return result['data']
for ticker in ('ZZZZ','0700'):
    args=dict(ticker=ticker,document_id='synthetic-2025')
    invoke('list_documents',dict(ticker=ticker))
    sections=invoke('get_document_sections',args)
    invoke('read_section',dict(args,ref=sections['sections'][0]['ref']))
    invoke('search_document',dict(args,query='Revenue'))
    tables=invoke('list_tables',args)
    if tables['tables']:
        invoke('get_table',dict(args,table_ref=tables['tables'][0]['table_ref']))
    invoke('get_page_content',dict(args,page_no=1))
    invoke('get_financial_statement',dict(args,statement_type='income_statement'))
    invoke('query_xbrl_facts',args)
assert not list(package.rglob('*.pyc'))
print(json.dumps(dict(package=str(package),calls=len(records),records=records)))
