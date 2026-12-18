"""Fetch the pinned map SDK in independent ranges. prepare-maps.sh verifies SHA-256 before extraction."""
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
import subprocess
import sys
import time


def main(url, dest, size):
    step = 1024 * 1024
    offsets = range(0, size, step)
    curl = ["curl", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", "12", "--max-time", "45", "-fsSL"]

    def fetch(start):
        end = min(start + step, size) - 1
        part = dest.with_suffix(f".part{start}")
        # Resume just the missing bytes, including after a runner retry. The
        # assembled archive must pass the pinned checksum before extraction.
        for attempt in range(9):
            offset = start + (part.stat().st_size if part.exists() else 0)
            if offset == end + 1:
                return part
            if offset > end:
                part.unlink()
                offset = start
            chunk = part.with_suffix(f".tmp{start}")
            chunk.unlink(missing_ok=True)
            result = subprocess.run([*curl, "--max-filesize", str(end-offset+1),
                                     "--range", f"{offset}-{end}", "-w", "%{http_code}",
                                     "-o", str(chunk), url], stdout=subprocess.PIPE)
            if (result.returncode in (0, 18, 28, 56) and result.stdout == b"206"
                    and chunk.exists() and 0 < chunk.stat().st_size <= end-offset+1):
                with part.open("ab") as output:
                    output.write(chunk.read_bytes())
                chunk.unlink()
                if part.stat().st_size == end-start+1:
                    return part
            time.sleep(1 + attempt)
        raise RuntimeError(f"Range {start}-{end} unavailable")

    files = {}
    with ThreadPoolExecutor(max_workers=10) as pool:
        pending = {pool.submit(fetch, start): start for start in offsets}
        for done in as_completed(pending):
            files[pending[done]] = done.result()
            print(f"Map SDK: {len(files)}/{len(offsets)} ranges complete", flush=True)
    with dest.open("wb") as output:
        for start in offsets:
            output.write(files[start].read_bytes())


if __name__ == "__main__":
    main(sys.argv[1], Path(sys.argv[2]), int(sys.argv[3]))
