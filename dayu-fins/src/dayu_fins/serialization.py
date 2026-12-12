from dataclasses import asdict, is_dataclass
from enum import Enum
from pathlib import Path

def json_default(value):
    if is_dataclass(value):
        return asdict(value)
    if isinstance(value, Enum):
        return value.value
    if isinstance(value, Path):
        return str(value)
    raise TypeError(type(value).__name__)
