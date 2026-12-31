"""Run only selected, tracked test files. Add file identities for CircleCI Insights."""
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'MinisKit'


def guestkit_reference(folder):
    # Reuse production URL, commit and integrity check. No Xcode binary downloads.
    sys.path.insert(0, str(APP / 'DeviceBuild'))
    import guest_dependency as dep
    archive = folder / 'reference.tar.gz'
    dep.fetch(f'https://codeload.github.com/{dep.REPO}/tar.gz/{dep.REV}', archive, dep.PIN)
    subprocess.run(['tar', '-xzf', archive, '--strip-components=1', '-C', folder], check=True)


def execute(atom, suite):
    path = Path(atom).relative_to('MinisKit')
    if '..' in path.parts or path.parts[0] != 'Tests' or not (APP / path).is_file():
        raise ValueError(f'Invalid test file: {atom}')
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        if path.suffix == '.mjs':
            # Node's stock JUnit reporter omits the test file. Run serially so
            # each case can be mapped to its exact source and timing atom.
            report = folder / 'node.xml'
            command = ['node', '--test', '--test-concurrency=1', '--test-reporter=junit',
                       f'--test-reporter-destination={report}', str(path)]
        elif str(path) == 'Tests/Alpine/poll_check.py':
            command = [sys.executable, str(path)]
        elif str(path) == 'Tests/GuestKit/audit.py':
            guestkit_reference(folder)
            command = [sys.executable, str(path), '--ref', str(folder), '--offline']
        else:
            raise ValueError(f'Unknown test: {path}')
        print('+', *command, flush=True)
        result = subprocess.run(command, cwd=APP, timeout=180)
        if path.suffix == '.mjs':
            cases = list(ET.parse(report).iter('testcase'))
            if not cases:
                raise RuntimeError(f'No JUnit cases for {atom}')
            for case in cases:
                case.set('file', atom)
                case.set('classname', atom)
                suite.append(case)
                for issue in case.findall('failure') + case.findall('error'):
                    print(atom, case.get('name'), issue.get('message'), issue.text, file=sys.stderr)
        if result.returncode and not suite.findall('.//failure') and not suite.findall('.//error'):
            result.check_returncode()
        if path.suffix == '.py':
            ET.SubElement(suite, 'testcase', name=path.stem, classname=atom, file=atom)


def main(output, atoms):
    if not atoms:
        raise SystemExit('No tests selected')
    root = ET.Element('testsuites')
    for atom in atoms:
        start = time.monotonic()
        suite = ET.SubElement(root, 'testsuite', name=atom)
        try:
            execute(atom, suite)
        except Exception as err:
            case = ET.SubElement(suite, 'testcase', name='runner', classname=atom, file=atom)
            ET.SubElement(case, 'failure', message=str(err)).text = str(err)
            print(f'{atom}: {err}', file=sys.stderr)
        elapsed = f'{time.monotonic() - start:.6f}'
        for case in suite:
            if not case.get('time'):
                case.set('time', elapsed)
        suite.attrib.update(time=elapsed, tests=str(len(suite)), failures=str(len(suite.findall('.//failure'))),
                            errors=str(len(suite.findall('.//error'))), skipped=str(len(suite.findall('.//skipped'))))
    output.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(root).write(output, encoding='utf-8', xml_declaration=True)
    if root.find('.//error') is not None or root.find('.//failure') is not None:
        raise SystemExit(1)


if __name__ == '__main__':
    main(Path(sys.argv[1]), sys.argv[2:])
