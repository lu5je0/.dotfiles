import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import type {DiskRates, Gpu, Process, Section} from '../../shared/types.ts';

export type LinuxProcess = Process & {canEnd: boolean};
export type DeviceSample = {
    processes?: LinuxProcess[];
    disk?: DiskRates | null;
    free?: number;
    gpu?: Gpu;
    rpm?: number | null;
    fan?: string;
};

Gio._promisify(Gio.DataInputStream.prototype, 'read_line_async');
Gio._promisify(Gio.OutputStream.prototype, 'write_all_async');
Gio._promisify(Gio.Subprocess.prototype, 'communicate_utf8_async');

const script = Gio.File.new_for_uri(import.meta.url).get_parent()!.get_child('monitor.py').get_path()!;
const command = ['/run/current-system/sw/bin/python3', '-I', '-S', script];

export async function terminate({pid, start}: Pick<Process, 'pid' | 'start'>) {
    const proc = Gio.Subprocess.new([...command, '--terminate', String(pid), String(start)],
        Gio.SubprocessFlags.STDERR_PIPE);
    const [, error] = await proc.communicate_utf8_async(null, null);
    if (!proc.get_successful())
        throw new Error(error?.trim() || '无法结束进程');
}

// 只在展开时保留一个采样进程，按需请求，不叠加慢速读取。
export class Monitor {
    private _cancel = new Gio.Cancellable();
    private _samples = 0;
    private _last = -Infinity;
    private _reading = false;
    private _process: Gio.Subprocess;
    private _input: Gio.DataInputStream;

    constructor(enabled: Section[]) {
        this._process = Gio.Subprocess.new([...command, '--watch', ...enabled],
            Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_PIPE);
        this._input = new Gio.DataInputStream({base_stream: this._process.get_stdout_pipe()!});
    }

    async sample(interval: number): Promise<DeviceSample | null> {
        const now = GLib.get_monotonic_time();
        // 首次展开先建立差分基线，避免选择 5 秒间隔后长时间没有 CPU 和磁盘读数。
        const delay = this._samples === 1 ? 0.25 : interval;
        if (this._reading || now - this._last < delay * 1e6)
            return null;
        this._reading = true;
        this._last = now;
        try {
            await this._process.get_stdin_pipe()!.write_all_async(new Uint8Array([10]),
                GLib.PRIORITY_DEFAULT, this._cancel);
            const [bytes] = await this._input.read_line_async(GLib.PRIORITY_DEFAULT, this._cancel);
            if (!bytes)
                throw new Error('监控进程已退出');
            this._samples++;
            return JSON.parse(new TextDecoder().decode(bytes));
        } finally {
            this._reading = false;
        }
    }

    stop() {
        this._cancel.cancel();
        this._process.force_exit();
    }
}
