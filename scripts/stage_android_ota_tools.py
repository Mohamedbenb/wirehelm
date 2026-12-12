"""Stage checksum-pinned Android OTA tools for the Wirehelm APK."""
import hashlib
from pathlib import Path
import urllib.request
import zipfile


ROOT = Path(__file__).resolve().parents[1] / 'build' / 'ota-android'
TOOLS = (
    ('avbroot.zip', 'avbroot',
     'https://github.com/chenxiaolong/avbroot/releases/download/v3.37.1/avbroot-3.37.1-aarch64-linux-android31.zip',
     'bd4445239bac7a8a6597b02a9a38354817b149b24a44e95311960044674432c7'),
    ('custota-tool.zip', 'custota-tool',
     'https://github.com/chenxiaolong/Custota/releases/download/v6.12/custota-tool-6.12-aarch64-linux-android31.zip',
     '20b160593a87a7c6783991c175330edc8731c8d80738b72fe3c32d1df8c5099a'),
    ('ksud-aarch64-musl', None,
     'https://github.com/tiann/KernelSU/releases/download/v3.3.1/ksud-aarch64-unknown-linux-musl',
     '2ea47fad00d5d9de4c4affd9e733ef1ba50a9f97c10fe50b767a20fa103d581a'),
)


def main():
    output = ROOT / 'jniLibs' / 'arm64-v8a'
    output.mkdir(parents=True, exist_ok=True)
    for name, entry, url, checksum in TOOLS:
        source = ROOT / name
        if not source.exists():
            temporary = source.with_suffix('.download')
            try:
                urllib.request.urlretrieve(url, temporary)
                if hashlib.sha256(temporary.read_bytes()).hexdigest() != checksum:
                    raise SystemExit(f'{name}: upstream checksum mismatch')
                temporary.replace(source)
            finally:
                temporary.unlink(missing_ok=True)
        content = source.read_bytes()
        if hashlib.sha256(content).hexdigest() != checksum:
            raise SystemExit(f'{name}: cached checksum mismatch')
        if entry:
            with zipfile.ZipFile(source) as archive:
                content = archive.read(entry)
        tool = {'avbroot.zip': 'avbroot', 'custota-tool.zip': 'custota',
                'ksud-aarch64-musl': 'ksud'}[name]
        staged = output / f'libwirehelm_ota_{tool}.so'
        staged.write_bytes(content)
        staged.chmod(0o755)
        print(f'{tool}: verified and staged')


if __name__ == '__main__':
    main()
