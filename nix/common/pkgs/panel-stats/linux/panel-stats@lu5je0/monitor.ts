import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import type {Extra, IOProcess, Traffic} from '../../shared/details.ts';
import {trafficLine} from './linux.ts';
import type {DiskRates, Gpu, Process, Section} from '../../shared/types.ts';

export type LinuxProcess = IOProcess & {canEnd: boolean};
export type DeviceSample = Extra & {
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

    async sample(interval: number, page = ''): Promise<DeviceSample | null> {
        const now = GLib.get_monotonic_time();
        // 首次展开先建立差分基线，避免选择 5 秒间隔后长时间没有 CPU 和磁盘读数。
        const delay = this._samples === 1 ? 0.25 : interval;
        if (this._reading || now - this._last < delay * 1e6)
            return null;
        this._reading = true;
        this._last = now;
        try {
            await this._process.get_stdin_pipe()!.write_all_async(new TextEncoder().encode(page + '\n'),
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

// 仅进程流量页启动系统已有的 NetHogs，退出页面时直接终止，不让采样进程派生常驻子进程。
export function watchTraffic(show: (rows: Traffic[], message?: string) => void) {
    const cancel = new Gio.Cancellable();
    let proc: Gio.Subprocess | undefined;
    async function read() {
        proc = Gio.Subprocess.new(['/run/wrappers/bin/nethogs', '-t', '-C', '-b', '-d', '1'],
            Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
        const stream = new Gio.DataInputStream({base_stream: proc.get_stdout_pipe()!});
        const decoder = new TextDecoder();
        let rows = new Map<number, Traffic>();
        while (!cancel.is_cancelled()) {
            const [bytes] = await stream.read_line_async(GLib.PRIORITY_DEFAULT, cancel);
            if (cancel.is_cancelled())
                return;
            if (!bytes)
                throw new Error('NetHogs exited');
            const line = decoder.decode(bytes).trim();
            if (line.startsWith('Refreshing')) {
                show([...rows.values()]);
                rows = new Map();
            } else {
                const row = trafficLine(line);
                if (row) {
                    const old = rows.get(row.pid);
                    rows.set(row.pid, {...row, up: row.up + (old?.up ?? 0), down: row.down + (old?.down ?? 0)});
                }
            }
        }
    }
    read().catch(() => {
        if (!cancel.is_cancelled())
            show([], '无法读取流量，请检查 NetHogs 权限');
    });
    return () => {
        cancel.cancel();
        proc?.force_exit();
    };
}
