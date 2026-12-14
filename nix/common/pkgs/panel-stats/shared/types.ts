import type {SECTIONS} from './stats.ts';

export type Section = keyof typeof SECTIONS;
export type Card = Exclude<Section, 'processes'>;
export type Theme = 'dark' | 'white';
export type Visibility = Record<Section, boolean>;
export type Preferences = {statusTheme: Theme; visible: Visibility};
export type SavedPreferences = {statusTheme?: string; visible?: Partial<Visibility>};
export type Ring = {radius: number; sweep: number; color: number[]};
export type CpuCounters = {user: number; system: number; idle: number};
export type CpuUsage = {busy: number; user: number; system: number};
export type Memory = {
    used: number; total: number; percent: number;
    breakdown?: {wired: number; compressed: number; cached: number};
};
export type NetworkCounters = {rx: number; tx: number; label?: string};
export type Network = Map<string, NetworkCounters>;
export type Rates = {up: number; down: number};
export type DiskCounters = Record<string, {read: number; write: number}>;
export type DiskRates = {read: number; write: number};
export type Reading = number | null | undefined;
export type Gpu = {busy?: Reading; vram?: Reading; temperature?: Reading; watts?: Reading};

export type Sample = {
    time: number;
    counters?: CpuCounters | null;
    memory?: Memory | null;
    network?: Network | null;
};
export type Usage = Sample & {networkTime?: number; cpu?: CpuUsage | null; rates?: Rates | null};
export type Timed<T> = T & {time: number};
export type History = {cpu: Timed<CpuUsage>[]; network: Timed<Rates>[]};
export type Charts = History & {disk: Timed<DiskRates>[]; fan: Timed<{rpm: number}>[]};
export type Sort = 'cpu' | 'rss';
export type Process = {
    pid: number;
    start: number;
    name: string;
    title?: string;
    cpu: number | null;
    rss: number;
};
