"""OTA preparation shared by the computer worker and Android runner."""
import hashlib
import json
import os
from pathlib import Path
import re
import ssl
import zipfile


def metadata(path):
    with zipfile.ZipFile(path) as archive:
        names = set(archive.namelist())
        required = {'payload.bin', 'payload_properties.txt', 'META-INF/com/android/metadata'}
        if not required.issubset(names):
            raise ValueError('Select a full Android A/B OTA ZIP.')
        entry = archive.getinfo('META-INF/com/android/metadata')
        if entry.file_size > 128 * 1024:
            raise ValueError('OTA metadata is too large.')
        values = dict(line.split('=', 1) for line in archive.read(entry).decode('utf-8').splitlines() if '=' in line)
    if values.get('ota-type') != 'AB' or values.get('pre-build') or values.get('pre-build-incremental'):
        raise ValueError('Incremental OTAs are unsupported. Choose the full OTA.')
    if not values.get('pre-device') or not values.get('post-build') or not values.get('post-timestamp', '').isdigit():
        raise ValueError('The OTA is missing device or build metadata.')
    return values


def inspect_ota(source, device, timestamp):
    info = metadata(source)
    if not device or device not in info['pre-device'].split('|'):
        raise ValueError('This OTA does not target this phone’s device codename.')
    if int(info['post-timestamp']) < int(timestamp):
        raise ValueError('The OTA build is older than the installed phone build.')
    return info


def prepare_bundle(plan, setup, source, work, output_name, expected_sha256, secrets,
                   status, digest, run, check_cancel):
    status('source')
    if digest(source) != expected_sha256:
        raise ValueError('The source OTA SHA-256 does not match the supplied checksum.')
    if source.stat().st_size != plan['inputBytes'] or source.stat().st_mtime_ns != plan['inputMtime']:
        raise ValueError('The source OTA changed after inspection.')
    avb = plan['avbroot']
    ksu = plan['ksud']
    trusted_avb = (setup / 'avb_pkmd.bin').read_bytes()
    trusted_cert = (setup / 'ota.crt').read_bytes()
    if hashlib.sha256(trusted_avb).hexdigest() != plan['avbFingerprint']:
        raise ValueError('The trusted AVB public key changed after inspection.')
    if hashlib.sha256(ssl.PEM_cert_to_DER_cert(trusted_cert.decode('utf-8'))).hexdigest() != plan['otaFingerprint']:
        raise ValueError('The OTA certificate changed after inspection.')
    pinned_avb = work / 'trusted-avb.bin'
    pinned_cert = work / 'trusted-ota.crt'
    pinned_avb.write_bytes(trusted_avb)
    pinned_cert.write_bytes(trusted_cert)
    # Keep host-tool execution serial after inconsistent parallel verification.
    environment = dict(os.environ, TMP=str(work), TEMP=str(work), TMPDIR=str(work), RAYON_NUM_THREADS='1')
    signing_env = dict(environment, WIREHELM_AVB_PASS=secrets.get('avb', ''), WIREHELM_OTA_PASS=secrets.get('ota', ''))
    status('keys')
    avb_public = work / 'avb-public.bin'
    ota_public = work / 'ota-public.bin'
    cert_public = work / 'cert-public.bin'
    run([avb, 'key', 'encode-avb', '--key', setup / 'avb.key', '--pass-env-var', 'WIREHELM_AVB_PASS', '--output', avb_public], work, signing_env)
    if avb_public.read_bytes() != trusted_avb:
        raise ValueError('The AVB private key does not match the trusted public key.')
    run([avb, 'key', 'encode-avb', '--key', setup / 'ota.key', '--pass-env-var', 'WIREHELM_OTA_PASS', '--output', ota_public], work, signing_env)
    run([avb, 'key', 'encode-avb', '--cert', pinned_cert, '--output', cert_public], work, environment)
    if ota_public.read_bytes() != cert_public.read_bytes():
        raise ValueError('The OTA private key does not match its certificate.')
    status('source_verify')
    run([avb, 'ota', 'verify', '--input', source], work, environment)
    status('extracting')
    images = work / 'images'
    images.mkdir()
    run([avb, 'ota', 'extract', '--input', source, '--directory', images,
                   '--partition', 'boot', '--partition', 'init_boot'], work, environment)
    status('compatibility')
    # KernelSU reads the target kernel's compression and KMI itself. The
    # scratch boot patch is used only to obtain that compatibility result.
    probe = run([ksu, 'boot-patch', '--boot', images / 'boot.img',
                           '--out', work, '--out-name', 'kmi-probe.img'], work, environment)
    match = re.search(r'^- KMI: (android[0-9]+-[0-9]+\.[0-9]+)$', probe, re.M)
    if not match:
        raise ValueError('KernelSU could not identify the target OTA kernel compatibility.')
    kmi = match[1]
    (work / 'kmi-probe.img').unlink()
    status('rooting', kmi=kmi)
    patched = work / 'kernelsu-init-boot.img'
    run([ksu, 'boot-patch', '--boot', images / 'init_boot.img', '--kmi', kmi,
                   '--out', work, '--out-name', patched.name], work, environment)
    status('signing')
    signed = work / 'signed-ota.zip'
    run([avb, 'ota', 'patch', '--input', source, '--output', signed,
                   '--key-avb', setup / 'avb.key', '--key-ota', setup / 'ota.key',
                   '--cert-ota', pinned_cert, '--pass-avb-env-var', 'WIREHELM_AVB_PASS',
                   '--pass-ota-env-var', 'WIREHELM_OTA_PASS', '--prepatched', patched], work, signing_env)
    status('verifying')
    run([avb, 'ota', 'verify', '--input', signed, '--cert-ota', pinned_cert,
                   '--public-key-avb', pinned_avb], work, environment)
    signed_info = metadata(signed)
    if signed_info['post-build'] != plan['build'] or plan['device'] not in signed_info['pre-device'].split('|'):
        raise ValueError('The signed OTA metadata does not match the selected source.')
    if source.stat().st_size != plan['inputBytes'] or source.stat().st_mtime_ns != plan['inputMtime']:
        raise ValueError('The source OTA changed during preparation.')
    if plan.get('custotaTool'):
        status('custota')
        custota = plan['custotaTool']
        csig = work / (output_name + '.csig')
        manifest = work / (plan['device'] + '.json')
        run([custota, 'gen-csig', '--input', signed, '--key', setup / 'ota.key',
             '--cert', pinned_cert, '--passphrase-env-var', 'WIREHELM_OTA_PASS',
             '--output', csig], work, signing_env)
        run([custota, 'show-csig', '--input', csig, '--cert', pinned_cert], work, environment)
        run([custota, 'gen-update-info', '--file', manifest, '--location', output_name],
            work, environment)
        info = json.loads(manifest.read_text(encoding='utf-8'))
        if info.get('full') != {'location_ota': output_name, 'location_csig': csig.name}:
            raise ValueError('Custota metadata does not reference this verified OTA.')
    secrets.clear()
    signing_env.clear()
    status('checksum')
    checksum = digest(signed)
    check_cancel()
    return dict(sha256=checksum, bytes=signed.stat().st_size, kmi=kmi)
