#!/usr/bin/env python3
"""Sign from the Aqua launchd domain so the existing login Keychain is available."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import uuid


def signing_identity(output):
    identities = re.findall(r'^\s*\d+\) ([0-9A-F]{40}) "(Apple Development:[^"]+)"', output, re.M)
    if len(identities) != 1:
        raise RuntimeError("Set MAIL_SIGN_IDENTITY to a valid code-signing identity; auto-selection needs exactly one Apple Development identity")
    return identities[0][0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    app = args.app.resolve()
    with (app / "Contents/Info.plist").open("rb") as f:
        identifier = plistlib.load(f)["CFBundleIdentifier"]
    identity = os.environ.get("MAIL_SIGN_IDENTITY")
    if not identity:
        output = subprocess.check_output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
        identity = signing_identity(output)
    command = ["/usr/bin/codesign", "--force", "--sign", identity, "--timestamp=none", "--identifier", identifier, str(app)]
    if identity == "-":  # Explicit opt-in for untrusted experimental builds only.
        subprocess.run(command, check=True)
    else:
        label = "io.github.bwgibb.mail-sign." + uuid.uuid4().hex
        domain = "gui/" + str(os.getuid())
        with tempfile.TemporaryDirectory(prefix="mail-sign-") as directory:
            root = Path(directory)
            log = root / "sign.log"
            job = root / "sign.plist"
            job.write_bytes(plistlib.dumps({
                "Label": label,
                "ProgramArguments": command,
                "RunAtLoad": True,
                "StandardOutPath": str(log),
                "StandardErrorPath": str(log),
            }))
            loaded = False
            try:
                subprocess.run(["/bin/launchctl", "bootstrap", domain, str(job)], check=True)
                loaded = True
                deadline = time.monotonic() + 45
                while time.monotonic() < deadline:
                    result = subprocess.run(["/bin/launchctl", "print", domain + "/" + label], capture_output=True, text=True, check=True)
                    match = re.search(r"last exit code = (\d+)", result.stdout)
                    if match and "state = not running" in result.stdout:
                        text = log.read_text() if log.exists() else ""
                        if int(match[1]):
                            raise RuntimeError(text.strip() or "codesign failed")
                        break
                    time.sleep(.1)
                else:
                    raise RuntimeError("Desktop signing did not finish in 45 seconds; check for a Keychain approval dialog on the Mac")
            finally:
                if loaded:
                    subprocess.run(["/bin/launchctl", "bootout", domain + "/" + label], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True)
    print("Signed " + identifier + " with " + ("ad-hoc identity (permissions may reset)" if identity == "-" else "stable development identity"))


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, OSError, KeyError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
