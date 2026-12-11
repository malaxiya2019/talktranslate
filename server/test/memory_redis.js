/**
 * 测试用内存 Redis 替身 — 仅实现信令服务器用到的命令。
 *
 * 所有 duplicate() 出来的客户端共享同一份数据，模拟真实 Redis 的多连接语义。
 */
export function createMemoryRedis() {
  const store = {
    hashes: new Map(),   // key → Map<field, value>
    strings: new Map(),  // key → { value, expiresAt }
    lists: new Map(),    // key → array（index 0 = head）
  };

  const makeClient = () => {
    const client = {
      isOpen: true,
      isReady: true,

      async connect() { client.isOpen = true; },
      async quit() { client.isOpen = false; },
      async disconnect() { client.isOpen = false; },
      on() { return client; },
      duplicate() { return makeClient(); },

      async hGet(key, field) {
        return store.hashes.get(key)?.get(field) ?? null;
      },
      async hSet(key, field, value) {
        if (!store.hashes.has(key)) store.hashes.set(key, new Map());
        const existed = store.hashes.get(key).has(field);
        store.hashes.get(key).set(field, String(value));
        return existed ? 0 : 1;
      },
      async hDel(key, field) {
        return store.hashes.get(key)?.delete(field) ? 1 : 0;
      },
      async hKeys(key) {
        return [...(store.hashes.get(key)?.keys() ?? [])];
      },
      async hIncrBy(key, field, increment) {
        if (!store.hashes.has(key)) store.hashes.set(key, new Map());
        const hash = store.hashes.get(key);
        const next = Number(hash.get(field) ?? 0) + Number(increment);
        hash.set(field, String(next));
        return next;
      },
      async hGetAll(key) {
        return Object.fromEntries(store.hashes.get(key) ?? []);
      },

      async lPush(key, ...values) {
        if (!store.lists.has(key)) store.lists.set(key, []);
        const list = store.lists.get(key);
        list.unshift(...values);
        return list.length;
      },
      async lTrim(key, start, stop) {
        const list = store.lists.get(key);
        if (!list) return "OK";
        const end = stop < 0 ? list.length + stop : stop;
        store.lists.set(key, list.slice(start, end + 1));
        return "OK";
      },
      async lRange(key, start, stop) {
        const list = store.lists.get(key) ?? [];
        const end = stop < 0 ? list.length + stop : stop;
        return list.slice(start, end + 1);
      },

      async setEx(key, seconds, value) {
        store.strings.set(key, {
          value: String(value),
          expiresAt: Date.now() + seconds * 1000,
        });
        return "OK";
      },
      async get(key) {
        const entry = store.strings.get(key);
        if (!entry) return null;
        if (entry.expiresAt <= Date.now()) {
          store.strings.delete(key);
          return null;
        }
        return entry.value;
      },
      async del(key) {
        const deletedString = store.strings.delete(key);
        const deletedHash = store.hashes.delete(key);
        const deletedList = store.lists.delete(key);
        return deletedString || deletedHash || deletedList ? 1 : 0;
      },

      async publish() { return 0; },
      async subscribe() { return 0; },
      async unsubscribe() { return 0; },
      async ping() { return "PONG"; },
    };
    return client;
  };

  return makeClient();
}
