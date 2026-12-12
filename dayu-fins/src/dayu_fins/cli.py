"""Protocol v1: one JSON envelope on stdout; upstream output is redacted stderr."""
import argparse
import contextlib
import importlib.metadata as metadata
import importlib.util
import inspect
import json
import logging
import os
from pathlib import Path
import platform
import re
import sys
import tempfile
from . import __version__, PROTOCOL_VERSION
from .errors import FinsError
from .serialization import json_default

TOOLS = {
 'list_documents': '列出本地文档', 'get_document_sections': '列出章节', 'read_section': '读取章节',
 'search_document': '检索文档', 'list_tables': '列出表格', 'get_table': '读取表格',
 'get_page_content': '读取页面', 'get_financial_statement': '读取财务报表', 'query_xbrl_facts': '查询XBRL数据'}


def version(name):
    try:
        return metadata.version(name)
    except metadata.PackageNotFoundError:
        return None


def available(name):
    return importlib.util.find_spec(name) is not None


def managed_data_dir():
    launcher = Path(sys.argv[0]).resolve()
    if launcher.parent.name == 'bin' and launcher.parent.parent.name == 'current' and launcher.parents[2].name == 'dayu-filings':
        return launcher.parents[4]
    # -m resolves argv[0] to the module; standalone layout is also anchored by sys.executable.
    executable = Path(sys.executable).resolve()
    for parent in executable.parents:
        if parent.name == 'current' and parent.parent.name == 'dayu-filings' and parent.parent.parent.name == 'plugins':
            return parent.parents[2]
    return None


def model_path(raw):
    root = managed_data_dir()
    return Path(raw or os.environ.get('DAYU_MODELS_DIR') or
        (root / 'models/dayu-filings/current' if root else Path.home() / 'Library/Application Support/Lynx/models/dayu-filings/current')).expanduser().resolve()


def sec_contact(raw):
    root = managed_data_dir()
    file = raw or os.environ.get('SEC_USER_AGENT_FILE')
    value = ''
    try:
        if file:
            value = Path(file).expanduser().read_text(encoding="utf-8").strip()
        elif os.environ.get('SEC_USER_AGENT'):
            value = os.environ['SEC_USER_AGENT'].strip()
        elif root:
            value = (root / 'plugins/dayu-filings/sec-user-agent').read_text(encoding="utf-8").strip()
    except (OSError, UnicodeDecodeError):
        pass
    return value if value and len(value) <= 200 and all(32 <= ord(c) <= 126 for c in value) and 'unconfigured@example.com' not in value.lower() else ''


class Redactor:
    def __init__(self, stream, secret):
        self.stream, self.secret = stream, secret
    def clean(self, text):
        text = self.diagnostic(text)
        return re.sub(r'\bua=[^\n]*', 'ua=[REDACTED]', text)
    def diagnostic(self, text):
        if not self.secret:
            return text
        if len(self.secret) < 3:
            return re.sub(r'(?<![A-Za-z0-9_])' + re.escape(self.secret) + r'(?![A-Za-z0-9_])', '[REDACTED]', text)
        return text.replace(self.secret, '[REDACTED]')
    def write(self, text):
        return self.stream.write(self.clean(text))
    def flush(self):
        self.stream.flush()


class RedactingFilter(logging.Filter):
    def __init__(self, sink):
        super().__init__()
        self.sink = sink
    def filter(self, record):
        record.msg = self.sink.clean(record.getMessage())
        record.args = ()
        return True


class Parser(argparse.ArgumentParser):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **dict(kwargs, allow_abbrev=False))
    def error(self, message):
        raise FinsError(2, 'INVALID_ARGS', 'Invalid command arguments', self.format_usage().strip())


@contextlib.contextmanager
def isolated_edgar_cache():
    # edgartools constructs its HTTP manager and runs cache migrations on import.
    # Neither inherited EDGAR_LOCAL_DATA_DIR nor HOME is ours to initialize/clean.
    previous = os.environ.get('EDGAR_LOCAL_DATA_DIR')
    with tempfile.TemporaryDirectory(prefix='dayu-fins-edgar-') as directory:
        os.environ['EDGAR_LOCAL_DATA_DIR'] = directory
        try:
            yield
        finally:
            if previous is None:
                os.environ.pop('EDGAR_LOCAL_DATA_DIR', None)
            else:
                os.environ['EDGAR_LOCAL_DATA_DIR'] = previous


def parser():
    p = Parser(prog='dayu-fins')
    sub = p.add_subparsers(dest='command', required=True)
    def common(cmd, workspace=False):
        cmd.add_argument('--models-dir')
        cmd.add_argument('--sec-user-agent-file')
        if workspace:
            cmd.add_argument('--workspace', default='~/Library/Application Support/Lynx/dayu-workspace')
    common(sub.add_parser('status'), True)
    models = sub.add_parser('models').add_subparsers(dest='action', required=True)
    for action in ('status', 'verify'):
        common(models.add_parser(action))
    models.add_parser('download').add_argument('--stage-dir', required=True)
    for name in ('download', 'process'):
        c = sub.add_parser(name)
        common(c, True)
        c.add_argument('--ticker', required=True)
        c.add_argument('--overwrite', action='store_true')
        if name == 'download':
            c.add_argument('--forms', nargs='+', default=[])
            c.add_argument('--start'); c.add_argument('--end')
            c.add_argument('--rebuild', action='store_true'); c.add_argument('--no-process', action='store_true')
        else:
            c.add_argument('--document-ids')
    ts = sub.add_parser('tools').add_subparsers(dest='action', required=True)
    ts.add_parser('list')
    c = ts.add_parser('call')
    c.add_argument('tool_name', choices=list(TOOLS)); c.add_argument('--workspace', required=True); c.add_argument('--args', required=True)
    c = sub.add_parser('template')
    c.add_argument('--name', choices=['qualitative'], default='qualitative'); c.add_argument('--path-only', action='store_true')
    return p


def workspace_status(raw):
    from .models import disk_usage
    ws = Path(raw).expanduser().resolve()
    portfolio = ws / 'portfolio'
    companies = sorted(p.name for p in portfolio.iterdir() if p.is_dir()) if portfolio.is_dir() else []
    return dict(path=str(ws), exists=ws.exists(), validDirectory=ws.is_dir(), hasPortfolio=portfolio.is_dir(),
        companyCount=len(companies), filingCount=sum(1 for p in portfolio.glob('*/filings/*/meta.json') if p.is_file()),
        diskUsageBytes=disk_usage(ws), companies=companies[:50])


def dispatch(a, secret):
    from . import models
    if a.command == 'status':
        full = available('docling')
        return dict(version=__version__, protocolVersion=1, dayuVersion=version('dayu-agent'), doclingVersion=version('docling'),
            tier='full' if full else 'light', arch=platform.machine(), doclingAvailable=full,
            doclingCoreAvailable=available('docling_core'), socksAvailable=available('socksio'), secUserAgentConfigured=bool(secret),
            models=models.status(model_path(a.models_dir)), workspace=workspace_status(a.workspace))
    if a.command == 'models':
        if a.action == 'status':
            return models.status(model_path(a.models_dir))
        if not available('docling'):
            raise FinsError(20, 'DOCLING_REQUIRED', 'Full package required', 'Switch to Full in the plugin page')
        if version('docling') != models.DOCLING_VERSION:
            raise FinsError(22, 'MODELS_MISSING', 'Unsupported Docling version')
        return models.download(Path(a.stage_dir).expanduser().resolve()) if a.action == 'download' else models.verify(model_path(a.models_dir))
    if a.command == 'template':
        spec = importlib.util.find_spec('dayu')
        if spec is None:
            raise FinsError(1, 'INTERNAL_ERROR', 'dayu-agent is not installed')
        path = Path(spec.origin).parent / 'assets/定性分析模板.md'
        return {'path': str(path)} if a.path_only else {'path': str(path), 'content': path.read_text()}
    if a.command == 'tools' and a.action == 'list':
        return {'tools': TOOL_SCHEMAS}
    if version('dayu-agent') != '0.1.4':
        raise FinsError(1, 'INTERNAL_ERROR', 'dayu-agent==0.1.4 required')
    if a.command == 'tools':
        arguments = json.loads(a.args)
        if not isinstance(arguments, dict):
            raise ValueError('Tool arguments must be an object')
        validate_tool_arguments(a.tool_name, arguments)
        from .runtime import tool_service
        service = tool_service(Path(a.workspace).expanduser().resolve())
        method = getattr(service, a.tool_name)
        try:
            inspect.signature(method).bind(**arguments)
        except TypeError as exc:
            raise ValueError('Invalid tool arguments') from exc
        try:
            return method(**arguments)
        except FileNotFoundError as exc:
            raise FinsError(30, 'TOOL_ERROR', 'Document not found') from exc
    from dayu.fins.ticker_normalization import normalize_ticker
    ticker = normalize_ticker(a.ticker)
    a.ticker = ticker.canonical
    with contextlib.ExitStack() as stack:
        if a.command == 'download' and not a.rebuild:
            if ticker.market == 'US':
                if not secret:
                    raise FinsError(21, 'SEC_USER_AGENT_REQUIRED', 'SEC contact information required',
                        'Fill in SEC contact information in Lynx 插件 → Dayu 财报; never fabricate it')
                os.environ['SEC_USER_AGENT'] = secret
            else:
                if not available('docling'):
                    raise FinsError(20, 'DOCLING_REQUIRED', 'Full package required', 'Switch to Full in the plugin page')
                path = model_path(a.models_dir)
                if version('docling') != models.DOCLING_VERSION:
                    raise FinsError(22, 'MODELS_MISSING', 'Unsupported Docling version')
                models.require_ready(path)
                stack.enter_context(models.configure_isolated_model_env(path, offline=True))
        if a.command == 'download' and not a.rebuild:
            import certifi
            os.environ.setdefault('SSL_CERT_FILE', certifi.where())
        from .runtime import execute
        return execute(a)


def main(argv=None):
    command, secret = '', ''
    try:
        a = parser().parse_args(argv)
        command = a.command + (' ' + a.action if hasattr(a, 'action') else '')
        secret = sec_contact(getattr(a, 'sec_user_agent_file', None))
        sink = Redactor(sys.stderr, secret)
        handler = logging.StreamHandler(sink)
        handler.addFilter(RedactingFilter(sink))
        root = logging.getLogger()
        old_handlers = root.handlers[:]
        root.handlers = [handler]
        logging.captureWarnings(True)
        try:
            with contextlib.ExitStack() as dispatch_context, contextlib.redirect_stderr(sink), contextlib.redirect_stdout(sink):
                if a.command == 'tools' and a.action == 'call':
                    dispatch_context.enter_context(isolated_edgar_cache())
                data = dispatch(a, secret)
        finally:
            root.handlers = old_handlers
            logging.captureWarnings(False)
        envelope = dict(ok=True, protocolVersion=PROTOCOL_VERSION, command=command, data=data)
        code = 0
    except Exception as exc:
        if isinstance(exc, FinsError):
            error = exc
        elif isinstance(exc, (ValueError, TypeError)) or type(exc).__name__ == 'ToolArgumentError':
            error = FinsError(2, 'INVALID_ARGS', 'Invalid arguments')
        elif type(exc).__name__ == 'ToolBusinessError':
            error = FinsError(30, 'TOOL_ERROR', 'Business tool failed')
        elif type(exc).__name__ == 'DoclingRuntimeInitializationError':
            error = FinsError(20, 'DOCLING_REQUIRED', 'Full package required')
        elif type(exc).__module__.split('.')[0] in {'httpx','httpcore','requests','urllib3'}:
            error = FinsError(40, 'NETWORK_ERROR', 'Network or upstream request failed')
        elif isinstance(exc, OSError):
            error = FinsError(10, 'WORKSPACE_ERROR', 'Workspace unavailable')
        else:
            error = FinsError(1, 'INTERNAL_ERROR', 'Operation failed')
        envelope = dict(ok=False, protocolVersion=1, command=command,
            error=dict(code=error.code, message=str(error), hint=error.hint), data=error.data)
        code = error.status
    redactor = Redactor(sys.stderr, secret)
    def sanitize(value, diagnostic=False):
        if isinstance(value, str):
            return redactor.diagnostic(value) if diagnostic else value
        if isinstance(value, list):
            return [sanitize(item, diagnostic) for item in value]
        if isinstance(value, dict):
            return {key: sanitize(item, key in {'message','hint','reason','reason_message','reasonMessage','error','contact','log'})
                for key, item in value.items()}
        return value
    plain = json.loads(json.dumps(envelope, default=json_default))
    print(json.dumps(sanitize(plain), ensure_ascii=False))
    return code

# Generated from the pinned 0.1.4 method signatures, kept static for zero-import tools list.
TOOL_SCHEMAS = [{'name': 'list_documents', 'description': '列出文档', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_types': {'type': 'Optional[list[str]]', 'required': False, 'default': None}, 'fiscal_years': {'type': 'Optional[list[int]]', 'required': False, 'default': None}, 'fiscal_periods': {'type': 'Optional[list[str]]', 'required': False, 'default': None}}}, {'name': 'get_document_sections', 'description': '列出章节', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}}}, {'name': 'read_section', 'description': '读取章节', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'ref': {'type': 'str', 'required': True}}}, {'name': 'search_document', 'description': '搜索文档', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'query': {'type': 'Optional[str]', 'required': False, 'default': None}, 'queries': {'type': 'Optional[list[str]]', 'required': False, 'default': None}, 'within_section_ref': {'type': 'Optional[str]', 'required': False, 'default': None}, 'mode': {'type': 'Optional[str]', 'required': False, 'default': None}, 'display_budget': {'type': 'Optional[int]', 'required': False, 'default': None}}}, {'name': 'list_tables', 'description': '列出表格', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'financial_only': {'type': 'bool', 'required': False, 'default': False}, 'within_section_ref': {'type': 'Optional[str]', 'required': False, 'default': None}}}, {'name': 'get_table', 'description': '读取表格', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'table_ref': {'type': 'str', 'required': True}}}, {'name': 'get_page_content', 'description': '读取页面', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'page_no': {'type': 'int', 'required': True}}}, {'name': 'get_financial_statement', 'description': '读取财务报表', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'statement_type': {'type': 'str', 'required': True}}}, {'name': 'query_xbrl_facts', 'description': '查询XBRL', 'parameters': {'ticker': {'type': 'str', 'required': True}, 'document_id': {'type': 'str', 'required': True}, 'concepts': {'type': 'Optional[list[str]]', 'required': False, 'default': None}, 'statement_type': {'type': 'Optional[str]', 'required': False, 'default': None}, 'period_end': {'type': 'Optional[str]', 'required': False, 'default': None}, 'fiscal_year': {'type': 'Optional[int]', 'required': False, 'default': None}, 'fiscal_period': {'type': 'Optional[str]', 'required': False, 'default': None}, 'min_value': {'type': 'Optional[float]', 'required': False, 'default': None}, 'max_value': {'type': 'Optional[float]', 'required': False, 'default': None}}}]


# The static tools-list schema is also the call boundary: do not coerce JSON values.
def validate_tool_arguments(name, arguments):
    import math
    def matches(value, declared):
        if declared.startswith('Optional['):
            return value is None or matches(value, declared[9:-1])
        if declared.startswith('list['):
            return type(value) is list and all(matches(item, declared[5:-1]) for item in value)
        if declared == 'float':
            try:
                return type(value) in (int, float) and math.isfinite(value)
            except OverflowError:
                return False
        return type(value) is {'str': str, 'bool': bool, 'int': int}[declared]
    schema = next(tool['parameters'] for tool in TOOL_SCHEMAS if tool['name'] == name)
    if any(key not in schema or not matches(value, schema[key]['type']) for key, value in arguments.items()):
        raise ValueError('Tool argument types must match the declared JSON schema')
