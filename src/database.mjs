import { randomUUID } from 'node:crypto';
import { closeSync, lstatSync, openSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { fileInfo, readJson, writeJson } from './system.mjs';

function owned(task) {
  const marker = join(task.dir, 'db-owner.json');
  if (!fileInfo(marker)?.isFile()) throw new Error('Test database has no ownership marker');
  const { id, device, inode, created } = readJson(marker);
  if (!/^[a-f\d-]{36}$/.test(id ?? '')) throw new Error('Invalid test database ownership marker');
  const path = join(task.dir, `test-${id}.sqlite`);
  const info = lstatSync(path, { bigint: true });
  if (!info.isFile() || info.nlink !== 1n || String(info.dev) !== device || String(info.ino) !== inode || String(info.birthtimeNs) !== created) {
    throw new Error('Test database identity changed. Refusing to use or delete it.');
  }
  return { path, marker };
}

export function databaseEnv(task) {
  if (!fileInfo(join(task.dir, 'db-owner.json'))) return {};
  return { BOSS_TEST_DB_PATH: owned(task).path };
}

export function createDatabase(task) {
  const marker = join(task.dir, 'db-owner.json');
  if (fileInfo(marker)) return owned(task).path;
  const id = randomUUID();
  const path = join(task.dir, `test-${id}.sqlite`);
  closeSync(openSync(path, 'wx', 0o600));
  const info = lstatSync(path, { bigint: true });
  writeJson(marker, { id, device: String(info.dev), inode: String(info.ino), created: String(info.birthtimeNs) });
  return path;
}

export function cleanDatabase(task) {
  const { path, marker } = owned(task);
  for (const suffix of ['-journal', '-shm', '-wal']) {
    if (fileInfo(path + suffix)) throw new Error('Close database clients and checkpoint before cleanup');
  }
  rmSync(path);
  rmSync(marker);
}
