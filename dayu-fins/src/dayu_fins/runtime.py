"""Only the write path constructs DefaultFinsRuntime (which recovers batches)."""
from pathlib import Path
from .errors import FinsError


class IncrementalFilingMaintenance:
    """dayu-agent 0.1.4's mirror cleanup is outside a Lynx download's scope.

    Keep real per-document persistence/rejection operations and overwrite flags.
    A requested date/form window never authorizes deleting other local filings.
    This adapter belongs to one runtime instance; the installed dependency is untouched.
    """
    def __init__(self, repository):
        self.repository = repository
    def __getattr__(self, name):
        return getattr(self.repository, name)
    def clear_filing_documents(self, ticker):
        return None
    def cleanup_stale_filing_documents(self, ticker, *, active_form_types, valid_document_ids):
        return 0


def _guard_explicit_sec_source_dates(runtime, start, end):
    """Constrain this instance's single-filing entry, before metadata reuse/write.

    The pinned SEC pipeline can expand SC 13 search windows. Its remote search
    policy stays intact; that cannot authorize touching an out-of-window source.
    """
    from dayu.fins.pipelines.sec_pipeline import SecPipeline
    from dayu.fins.pipelines.sec_form_utils import parse_date
    lower = parse_date(start, is_end=False) if start else None
    upper = parse_date(end, is_end=True) if end else None
    build_pipeline = runtime._build_pipeline_for_ticker
    def scoped_pipeline(ticker):
        pipeline = build_pipeline(ticker)
        if isinstance(pipeline, SecPipeline):
            download_one = pipeline._download_single_filing_stream
            async def scoped_download(*, filing, **kwargs):
                date = parse_date(filing.filing_date, is_end=False)
                if (lower is not None and date < lower) or (upper is not None and date > upper):
                    return
                async for event in download_one(filing=filing, **kwargs):
                    yield event
            pipeline._download_single_filing_stream = scoped_download
        return pipeline
    runtime._build_pipeline_for_ticker = scoped_pipeline


def _usable_download(item):
    return bool(item.document_id and item.status.value in {'downloaded', 'skipped'}
        and item.skip_reason not in {'candidate_not_found', '6k_filtered', 'rejection_registry'}
        and not item.failed_files)


def tool_service(workspace):
    if not workspace.is_dir():
        raise FinsError(10, "WORKSPACE_ERROR", "Workspace must be an existing directory")
    from dayu.fins.storage._fs_repository_factory import build_fs_repository_set
    from dayu.fins.storage import FsCompanyMetaRepository, FsSourceDocumentRepository, FsProcessedDocumentRepository
    from dayu.fins.processors.registry import build_fins_processor_registry
    from dayu.fins.tools.service import FinsToolService
    shared = build_fs_repository_set(workspace_root=workspace, create_directories=False)
    def repository(cls):
        return cls(workspace_root=workspace, repository_set=shared,
            **({"create_directories": False} if cls is FsSourceDocumentRepository else {}))
    return FinsToolService(company_repository=repository(FsCompanyMetaRepository),
        source_repository=repository(FsSourceDocumentRepository),
        processed_repository=repository(FsProcessedDocumentRepository),
        processor_registry=build_fins_processor_registry())


def _sec_retry_exhausted(error):
    # dayu-agent 0.1.4 intentionally wraps exhausted HTTP retries in RuntimeError.
    trace = error.__traceback__
    while trace and trace.tb_next:
        trace = trace.tb_next
    return (trace is not None and trace.tb_frame.f_globals.get('__name__') == 'dayu.fins.downloaders.sec_downloader'
        and trace.tb_frame.f_code.co_name == '_execute_sec_request'
        and str(error).startswith(('GET JSON 失败: url=', '下载失败: url=', '条件下载失败: url=')))


def _process_outcome(result):
    from dataclasses import asdict
    data = asdict(result)
    failures = [item for item in (*result.filings, *result.materials) if item.status == 'failed']
    failed = result.filing_summary.failed + result.material_summary.failed
    good = max(result.filing_summary.processed + result.filing_summary.skipped
        + result.material_summary.processed + result.material_summary.skipped,
        sum(item.status in {'processed', 'skipped'} for item in (*result.filings, *result.materials)))
    partial = bool(failures or failed or result.status in {'failed', 'error'})
    data.update(partialFailure=partial, failures=failures)
    if partial and not good:
        raise FinsError(30, 'TOOL_ERROR', 'All document processing failed', data=data)
    return data


def execute(args):
    from dayu.contracts.fins import FinsCommand, FinsCommandName, DownloadCommandPayload, ProcessCommandPayload
    from dayu.fins.service_runtime import DefaultFinsRuntime
    explicit_ids = getattr(args, 'document_ids', None)
    ids = tuple(item.strip() for item in explicit_ids.split(',') if item.strip()) if explicit_ids is not None else ()
    if explicit_ids is not None and not ids:
        raise ValueError('Explicit document IDs must not be empty')
    runtime = DefaultFinsRuntime.create(workspace_root=Path(args.workspace).expanduser().resolve())
    if args.command == 'process':
        return _process_outcome(runtime.execute(FinsCommand(FinsCommandName.PROCESS, ProcessCommandPayload(
            ticker=args.ticker, document_ids=ids, overwrite=args.overwrite))).data)
    # The upstream filesystem repositories still own all writes and batches; only
    # whole-ticker / whole-form mirror pruning is denied for this incremental CLI.
    if hasattr(runtime, 'filing_maintenance_repository'):
        runtime.filing_maintenance_repository = IncrementalFilingMaintenance(runtime.filing_maintenance_repository)
    if (args.start or args.end) and not args.rebuild and hasattr(runtime, '_build_pipeline_for_ticker'):
        _guard_explicit_sec_source_dates(runtime, args.start, args.end)
    try:
        result = runtime.execute(FinsCommand(FinsCommandName.DOWNLOAD, DownloadCommandPayload(
            ticker=args.ticker, form_type=tuple(f for item in args.forms for f in item.split(',')),
            start_date=args.start, end_date=args.end, overwrite=args.overwrite, rebuild=args.rebuild))).data
    except RuntimeError as error:
        if _sec_retry_exhausted(error):
            raise FinsError(40, 'NETWORK_ERROR', 'SEC request retries exhausted') from error
        raise
    failures = [f for f in result.filings if f.failed_files or f.status.value == 'failed']
    # Empty/filtered placeholders are not usable documents. Without item rows,
    # only an explicit downloaded count proves success; generic skipped does not.
    good = sum(_usable_download(f) for f in result.filings) if result.filings else result.summary.downloaded + result.summary.reused_downloads
    if result.status in {'failed', 'error'} or ((failures or result.summary.failed) and not good):
        raise FinsError(40, 'NETWORK_ERROR', 'Download pipeline failed', data=result)
    data = {'download': result, 'partialFailure': bool(failures or result.summary.failed), 'failures': failures}
    targets = tuple(dict.fromkeys(f.document_id for f in result.filings if _usable_download(f)))
    if not args.no_process and targets:
        processed = runtime.execute(FinsCommand(FinsCommandName.PROCESS,
            ProcessCommandPayload(ticker=args.ticker, document_ids=targets, overwrite=args.overwrite))).data
        try:
            data['process'] = _process_outcome(processed)
        except FinsError as error:
            data.update(process=error.data, partialFailure=True)
            data['failures'] += [{'phase': 'process', 'document': f} for f in error.data['failures']]
            raise FinsError(error.status, error.code, str(error), data=data) from error
        data['partialFailure'] |= data['process']['partialFailure']
        data['failures'] += [{'phase': 'process', 'document': f} for f in data['process']['failures']]
    return data
