// Provide T3's synchronous Storage interface over an isolated file snapshot.
// Swift commits the resulting JSON atomically before updating the composer.
declare global { var stashContents: string | null }
Object.defineProperty(globalThis, 'localStorage', { value: {
  getItem: () => globalThis.stashContents ?? null,
  setItem: (_key: string, value: string) => { globalThis.stashContents = value },
  // T3 deletes its obsolete v1 key at startup. Native stores only v2.
  removeItem: () => {},
} })
export {}
