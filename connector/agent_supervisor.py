"""Quiet, single-instance supervisor for the local Windows collector."""
from pathlib import Path
import msvcrt


class SingleInstance:
    def __init__(self, path: Path):
        self.path = Path(path)
        self.handle = None

    def acquire(self) -> bool:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        handle = self.path.open('a+b')
        handle.seek(0, 2)
        if handle.tell() == 0:
            handle.write(b'0')
            handle.flush()
        handle.seek(0)
        try:
            msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError:
            handle.close()
            return False
        self.handle = handle
        return True

    def release(self):
        if self.handle is not None:
            self.handle.seek(0)
            msvcrt.locking(self.handle.fileno(), msvcrt.LK_UNLCK, 1)
            self.handle.close()
            self.handle = None


def supervise(spawn, stop_requested, report, sleep, clock) -> None:
    """Restart a child after unexpected exit without collecting credentials."""
    failures = 0
    while not stop_requested():
        started = clock()
        try:
            child = spawn()
            report('collecting', 'Coletor iniciado')
            child.wait()
        except Exception as exc:
            report('restarting', f'Coletor indisponível: {type(exc).__name__}')
        if stop_requested():
            break
        if clock() - started >= 600:
            failures = 0
        failures += 1
        delay = min(60, 2 ** min(failures - 1, 6))
        report('restarting', f'Reiniciando coleta em {delay}s')
        sleep(delay)

