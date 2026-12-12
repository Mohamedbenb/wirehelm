"""Android job adapter. File access and subprocesses belong to the app."""
import hashlib
import json
from pathlib import Path
import ssl

from ota_pipeline import inspect_ota, prepare_bundle


def prepare(callback, workspace, request_json, avb_pass, ota_pass):
    request = json.loads(request_json)
    work = Path(workspace)
    setup = work / 'keys'
    source = work / 'source.zip'
    output = work / 'output'
    output.mkdir()
    try:
        info = inspect_ota(source, request['device'], request['timestamp'])
        plan = dict(request, build=info['post-build'], inputBytes=source.stat().st_size,
                    inputMtime=source.stat().st_mtime_ns,
                    avbFingerprint=hashlib.sha256((setup / 'avb_pkmd.bin').read_bytes()).hexdigest(),
                    otaFingerprint=hashlib.sha256(ssl.PEM_cert_to_DER_cert(
                        (setup / 'ota.crt').read_text(encoding='utf-8'))).hexdigest())

        def status(phase, **details):
            callback.update(phase, json.dumps(details))

        def run(args, cwd, env):
            # The Android app supplies its own environment and only accepts
            # the small set of tool variables used by the shared pipeline.
            names = ('TMPDIR', 'RAYON_NUM_THREADS', 'WIREHELM_AVB_PASS', 'WIREHELM_OTA_PASS')
            options = {name: env[name] for name in names if name in env}
            return callback.runTool(json.dumps([str(arg) for arg in args]), str(cwd), json.dumps(options))

        status('source', build=info['post-build'])
        result = prepare_bundle(
            plan, setup, source, output, request['name'], request['sha256'],
            dict(avb=str(avb_pass), ota=str(ota_pass)), status,
            lambda path: callback.digest(str(path)), run, callback.checkCancelled,
        )
        return json.dumps(result)
    except (ValueError, OSError) as error:
        # Caller errors from the common pipeline are already suitable for UI.
        # File/provider errors are reported without exposing internal paths.
        return json.dumps({'error': str(error) if isinstance(error, ValueError)
                           else 'Could not read or write the OTA working files.'})
