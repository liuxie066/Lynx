"""Model imports occur only inside an isolated environment, never during probes."""
import contextlib
import importlib.metadata
import json
import os
from pathlib import Path
import shutil
import tempfile
from datetime import datetime, timezone
from .errors import FinsError

DOCLING_VERSION = "2.90.0"
REPOS = ["docling-project--docling-layout-heron", "docling-project--docling-models"]


def disk_usage(path):
    return sum(p.stat().st_size for p in path.rglob('*') if p.is_file() and not p.is_symlink()) if path.is_dir() else 0


@contextlib.contextmanager
def configure_isolated_model_env(target_dir, *, offline):
    previous = dict(os.environ)
    with contextlib.ExitStack() as stack:
        for key in list(os.environ):
            if key.startswith(('HF_', 'DOCLING_')) or key in {
                'HUGGINGFACE_HUB_CACHE', 'HUGGINGFACE_ASSETS_CACHE', 'TRANSFORMERS_CACHE', 'TORCH_HOME', 'TRANSFORMERS_OFFLINE'}:
                os.environ.pop(key, None)
        cache = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix='dayu-fins-models-'))) if offline else target_dir
        os.environ.update(DOCLING_ARTIFACTS_PATH=str(target_dir), HF_HOME=str(cache / '.hf-cache'),
            DOCLING_CACHE_DIR=str(cache / '.docling-cache'), TORCH_HOME=str(cache / '.torch-cache'))
        if offline:
            os.environ.update(HF_HUB_OFFLINE='1', TRANSFORMERS_OFFLINE='1')
        try:
            yield
        finally:
            os.environ.clear()
            os.environ.update(previous)


def status(path):
    missing = []
    try:
        manifest = json.loads((path / 'models-manifest.json').read_text())
        if not isinstance(manifest, dict):
            manifest = {}
        if manifest.get('schemaVersion') != 1 or manifest.get('doclingVersion') != DOCLING_VERSION:
            missing.append('models-manifest.json: incompatible version')
    except (OSError, ValueError):
        manifest = {}
        missing.append('models-manifest.json')
    layout = path / REPOS[0]
    table = path / REPOS[1] / 'model_artifacts/tableformer/accurate'
    for directory, config in [(layout, 'config.json'), (table, 'tm_config.json')]:
        if not (directory / config).is_file() or (directory / config).stat().st_size == 0:
            missing.append(str((directory / config).relative_to(path)))
        if not any(p.is_file() and p.stat().st_size > 0 for ext in ('*.safetensors', '*.pt', '*.bin') for p in directory.glob(ext)):
            missing.append(str(directory.relative_to(path)) + '/weights')
    return dict(path=str(path), ready=not missing, doclingVersion=manifest.get('doclingVersion'),
        diskUsageBytes=disk_usage(path), missingArtifacts=missing)


def require_ready(path):
    result = status(path)
    if not result['ready']:
        raise FinsError(22, 'MODELS_MISSING', 'PDF models missing or incompatible', 'Install Full in the plugin page', result)
    return result


def minimal_pdf():
    objects = [b'<< /Type /Catalog /Pages 2 0 R >>', b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
        b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
    stream = b'BT /F1 16 Tf 72 720 Td (Offline filings smoke test) Tj ET'
    objects.append(b'<< /Length %d >>\nstream\n' % len(stream) + stream + b'\nendstream')
    pdf, offsets = b'%PDF-1.4\n', [0]
    for number, obj in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf += b'%d 0 obj\n' % number + obj + b'\nendobj\n'
    start = len(pdf)
    pdf += b'xref\n0 6\n0000000000 65535 f \n' + b''.join(b'%010d 00000 n \n' % offset for offset in offsets[1:])
    return pdf + b'trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % start


def verify(path):
    result = require_ready(path)
    try:
        with configure_isolated_model_env(path, offline=True):
            from huggingface_hub import constants
            from docling.datamodel.settings import settings
            assert constants.is_offline_mode()
            assert settings.artifacts_path == path
            from dayu.docling_runtime import convert_pdf_bytes_with_docling
            converted = convert_pdf_bytes_with_docling(minimal_pdf(), stream_name='smoke.pdf')
            if not converted.document.pages or 'Offline filings' not in converted.document.export_to_markdown():
                raise ValueError('PDF smoke produced no expected text')
    except Exception as exc:
        raise FinsError(22, 'MODELS_MISSING', 'Offline PDF verification failed') from exc
    return dict(result, verified=True)


def download(path):
    if path.name == 'current':
        raise ValueError('Use a staging directory; current is installer-owned')
    if path.exists() and any(path.iterdir()):
        raise ValueError('Staging directory must be empty')
    with configure_isolated_model_env(path, offline=False):
        import certifi
        os.environ.setdefault('SSL_CERT_FILE', certifi.where())
        from docling.utils.model_downloader import download_models
        download_models(output_dir=path, with_layout=True, with_tableformer=True,
            with_code_formula=False, with_picture_classifier=False, with_rapidocr=False)
    for name in ('.hf-cache', '.docling-cache'):
        shutil.rmtree(path / name, ignore_errors=True)
    manifest = dict(schemaVersion=1, doclingVersion=DOCLING_VERSION, repos=REPOS,
        diskUsageBytes=disk_usage(path), downloadedAt=datetime.now(timezone.utc).isoformat())
    (path / 'models-manifest.json').write_text(json.dumps(manifest))
    require_ready(path)
    return dict(stagedDir=str(path), doclingVersion=DOCLING_VERSION, diskUsageBytes=disk_usage(path))
