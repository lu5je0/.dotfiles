import Gio from 'gi://Gio';
import {ExtensionState, loadExtensionMetadata} from 'resource:///org/gnome/shell/misc/extensionUtils.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

export async function reload(uuid) {
    const manager = Main.extensionManager;
    const entry = manager.lookup(uuid);
    if (entry?.state !== ExtensionState.ACTIVE || !entry.stateObj)
        throw new Error(`${uuid} 未启用`);

    const dir = Gio.File.new_for_uri(import.meta.url).get_parent().get_child(uuid);
    const metadata = loadExtensionMetadata(uuid, dir);
    if (JSON.stringify(metadata) !== JSON.stringify(entry.metadata))
        throw new Error('扩展元数据已变化，请正常安装并重新登录');

    const old = entry.stateObj;
    const {default: Extension} = await import(dir.get_child('extension.js').get_uri());
    const next = new Extension(old.metadata);
    for (const method of [old.enable, old.disable, next.enable, next.disable]) {
        if (typeof method !== 'function' || method.constructor.name === 'AsyncFunction')
            throw new Error('仅支持同步实现 enable() 和 disable() 的扩展');
    }
    if (manager.lookup(uuid) !== entry || entry.state !== ExtensionState.ACTIVE || entry.stateObj !== old)
        throw new Error('加载期间扩展状态已改变，已取消替换');

    // 只替换目标实例，保留 Shell 管理的样式、扩展顺序和启用状态。
    old.disable();
    try {
        next.enable();
        entry.stateObj = next;
    } catch (error) {
        const errors = [`新版启用失败（${error}）`];
        try {
            next.disable();
        } catch (cleanupError) {
            errors.push(`新版清理失败（${cleanupError}）`);
        }
        try {
            old.enable();
            errors.push('旧版已重新启用');
        } catch (restoreError) {
            errors.push(`旧版恢复失败（${restoreError}）`);
        }
        throw new Error(errors.join('，'));
    }
    return `OK · ${uuid}`;
}
