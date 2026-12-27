"""Disposable Reprobuild workspace for Python acceptance tests.

The Python counterpart of ``repro_workspace_fixture.nim``, writing the same
layout under ``<scratch>``:

    origins/<repo>.git              bare "remote" per repo
    <workspace>/                    the workspace root
      .repro/workspace-state.toml   active project set: <project>
      projects/<project>.toml       one remote and member repo per name
      repos/<repo>.toml             fragment, mainline ``main``
      <repo>/                       clone of origins/<repo>.git, one pushed commit

A test that brings its own source for a workspace role (a fixture Agent
Harbor, say) declares it here, so the role resolves to that checkout whatever
workspace, if any, encloses the checkout the test runs from. Git runs with an
argv, never a shell, and with a fixture identity in its environment; no global
or repository configuration is written.
"""
import os
from pathlib import Path
import shutil
import subprocess
from urllib.parse import quote

ISONIM = Path(__file__).resolve().parents[2]
GIT_IDENTITY = {'GIT_AUTHOR_NAME': 'tester', 'GIT_AUTHOR_EMAIL': 'test@test',
                'GIT_COMMITTER_NAME': 'tester', 'GIT_COMMITTER_EMAIL': 'test@test'}


def git(*args, cwd):
    """Run git; raise with its output when it fails."""
    result = subprocess.run(['git', '-c', 'commit.gpgsign=false', '-c', 'core.autocrlf=false', *args],
                            cwd=cwd, env={**os.environ, **GIT_IDENTITY},
                            capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(f'git {" ".join(args)} (in {cwd}) failed ({result.returncode}):\n'
                           + result.stdout + result.stderr)
    return result.stdout.strip()


def _file_url(path):
    return 'file://' + quote(Path(path).as_posix(), safe='/:')


def create_workspace(scratch, repos, *, project='isonim', name='ws', files=None):
    """Create the workspace ``scratch/name`` whose active project declares
    ``repos``, each a clone of its own bare origin with one published commit.
    ``files`` maps a repo to {relative path: text} for that commit."""
    scratch = Path(scratch)
    workspace = scratch / name
    (scratch / 'origins').mkdir(parents=True, exist_ok=True)
    for directory in ['projects', 'repos', '.repro']:
        (workspace / directory).mkdir(parents=True)
    manifest = (f'schema = "reprobuild.workspace.project.v1"\n\n'
                f'[project]\nname = "{project}"\n')
    for repo in repos:
        origin = scratch / 'origins' / (repo + '.git')
        git('init', '-q', '--bare', '-b', 'main', str(origin), cwd=scratch)
        git('clone', '-q', str(origin), str(workspace / repo), cwd=scratch)
        checkout = workspace / repo
        git('symbolic-ref', 'HEAD', 'refs/heads/main', cwd=checkout)
        initial = {'README.md': repo + '\n', **(files or {}).get(repo, {})}
        for relative, text in initial.items():
            (checkout / relative).parent.mkdir(parents=True, exist_ok=True)
            (checkout / relative).write_text(text)
        git('add', '-A', cwd=checkout)
        git('commit', '-q', '-m', 'initial', cwd=checkout)
        git('push', '-q', 'origin', 'HEAD:main', cwd=checkout)
        git('fetch', '-q', 'origin', cwd=checkout)
        git('branch', '-q', '--set-upstream-to=origin/main', cwd=checkout)
        manifest += (f'\n[[remote]]\nname = "{repo}-origin"\n'
                     f'fetch = "{_file_url(origin)}"\n')
        (workspace / 'repos' / (repo + '.toml')).write_text(
            'schema = "reprobuild.workspace.repo.v2"\n\n[repo]\n'
            f'name = "{repo}"\npath = "{repo}"\nremote = "{repo}-origin"\nmainline = "main"\n')
    manifest += '\nmember_repos = [\n' + ''.join(f'  "{repo}",\n' for repo in repos) + ']\n'
    (workspace / 'projects' / (project + '.toml')).write_text(manifest)
    (workspace / '.repro' / 'workspace-state.toml').write_text(
        'schema = "reprobuild.workspace.state.v1"\n\n[workspace]\n'
        f'project = "{project}"\nprojects = ["{project}"]\nbranch = "main"\n')
    return workspace


def install_cli(workspace, cli):
    """Copy the built ``isonim`` CLI into the workspace's ``isonim`` checkout,
    where it resolves workspace roles as a CLI built in that checkout would.

    A copy, not a symlink: the CLI locates its checkout from its own
    executable path, which the kernel reports with links resolved."""
    checkout = Path(workspace) / 'isonim'
    if not (checkout / '.git').exists():
        raise RuntimeError('The workspace does not declare an isonim checkout: ' + str(workspace))
    shutil.copyfile(ISONIM / 'isonim.nimble', checkout / 'isonim.nimble')
    target = checkout / 'build/bin/isonim'
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(cli, target)
    return target
