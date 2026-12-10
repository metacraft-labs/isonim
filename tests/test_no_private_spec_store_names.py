#!/usr/bin/env python3
"""No tracked file names a private specification repository.

This repository is public. The specifications, milestones and issues it was
built against live in repositories that are not, and a public tree must not
name or link a private repository (the public/private boundary rule of the
Metacraft repository policy). Citations of those documents are written as
`spec:<store>/<path>` handles instead -- see
`docs/contributors/spec-citations.md`, which is also where the open decision
about how such citations should ultimately be handled is recorded.

The names this gate refuses are stored as SHA-256 digests, not as text, so the
gate does not itself publish the names it exists to keep out. That is not
secrecy -- the digests of short names are easy to confirm -- it only keeps the
names out of the tree's text. To add a name, append the digest of its
lower-case spelling (`printf %s NAME | sha256sum`).

A file is scanned as text; every maximal run of `[a-z0-9_-]` (lower-cased) is
split at hyphens and underscores, and every contiguous hyphen-joined sub-run is checked, so a
name is caught inside a path, a URL, a longer hyphenated word, with
underscores for hyphens, or in any case. Not caught: a name split across a line
break, or spelled with spaces, dots or camel case -- none occurs in the tree.

Runs against the real tracked tree (`git ls-files`); the self-check runs the
same scanner on a temporary file with a synthetic digest list. No mocks.
"""
from pathlib import Path
import hashlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent

# Private specification / policy / planning repositories, by digest.
PRIVATE_SPEC_STORE_DIGESTS = frozenset({
    '6c0a19d730fb1450a7406145251169df967774f781d1a47cd1daf31a9c710f21',
    'd3ab5ffca8a61da68e479939b8ad30e281441c5d649e09a9133c844ff1535ff4',
    '232c9e0d3998803c07951b91bfefd0c33b49458db504db6781eed8ca3e9afd75',
    '2afd8cd008e20e0375307ac1b5a38bc89868b60d99b09ef943d2bfb8006f6c2d',
    '9b5f0dd3d95fcfff3edda3e226ae2b194c55b54d248e2b72a5529b45beeb4a54',
    '20f699a4a587d090e706c2301a82d2541a577df93f40d219707f65ae781c7393',
    '08c9d290a7595a68789413904360e5bc46ee7cec6398f8349e8e7593e3a64c78',
})

TOKEN = re.compile(r'[a-z0-9_-]+')


def digest(name: str) -> str:
    return hashlib.sha256(name.encode()).hexdigest()


def offending_lines(text: str, digests: frozenset) -> list[int]:
    hits = []
    for number, line in enumerate(text.splitlines(), 1):
        for token in TOKEN.findall(line.lower()):
            parts = token.replace('_', '-').split('-')
            if any(digest('-'.join(parts[i:j])) in digests
                   for i in range(len(parts))
                   for j in range(i + 2, len(parts) + 1)):
                hits.append(number)
                break
    return hits


def scan(paths, digests: frozenset) -> list[str]:
    found = []
    for path in paths:
        try:
            data = path.read_bytes()
        except (FileNotFoundError, IsADirectoryError):
            continue
        if b'\0' in data:
            continue
        text = data.decode('utf-8', errors='replace')
        found.extend(f'{path.relative_to(ROOT) if path.is_relative_to(ROOT) else path}:{n}'
                     for n in offending_lines(text, digests))
    return found


def tracked_files() -> list[Path]:
    out = subprocess.run(['git', 'ls-files', '-z'], cwd=ROOT, check=True,
                         capture_output=True).stdout
    return [ROOT / p for p in out.decode().split('\0') if p]


def self_check() -> None:
    synthetic = frozenset({digest('example-private-store')})
    with tempfile.TemporaryDirectory() as tmp:
        sample = Path(tmp) / 'sample.nim'
        sample.write_text(
            '## clean line\n'
            '## see Example-Private-Store/Spec.md\n'
            '## https://github.com/org/example-private-store-archive/blob/x\n'
            '## spec:example/Spec.md is the handle form\n'
            '## example_private_store-v2 is caught too\n'
            '## example-private and store apart are fine\n')
        assert scan([sample], synthetic) == [f'{sample}:2', f'{sample}:3', f'{sample}:5'], \
            scan([sample], synthetic)
    assert len(PRIVATE_SPEC_STORE_DIGESTS) == 7
    assert all(re.fullmatch(r'[0-9a-f]{64}', d) for d in PRIVATE_SPEC_STORE_DIGESTS)


def main() -> int:
    self_check()
    found = scan(tracked_files(), PRIVATE_SPEC_STORE_DIGESTS)
    if found:
        print('A tracked file names a private specification repository.\n'
              'Cite the document as a spec:<store>/<path> handle instead '
              '(docs/contributors/spec-citations.md):', file=sys.stderr)
        for where in found:
            print(f'  {where}', file=sys.stderr)
        return 1
    print('no tracked file names a private specification repository')
    return 0


if __name__ == '__main__':
    sys.exit(main())
