// Klien Supabase tiruan untuk uji lokal: meneruskan RPC ke test/dev-server.mjs (PostgreSQL lokal).
// Tidak pernah dipakai di GitHub Pages.
export function createMockClient(cfg) {
  const email = () => { try { return localStorage.getItem('mock_email'); } catch { return null; } };
  const post = async (body) => (await fetch('/mock/rpc', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) })).json();
  return {
    auth: {
      async getSession() {
        const e = email();
        if (!e) return { data: { session: null } };
        const r = await post({ op: 'uid', email: e });
        return { data: { session: { user: { id: r.uid, email: e } } } };
      },
      async signInWithOAuth() {
        localStorage.setItem('mock_email', cfg.mockLoginEmail || 'andi@gmail.com');
        location.reload();
        return { error: null };
      },
      async signOut() { localStorage.removeItem('mock_email'); return { error: null }; },
    },
    async rpc(fn, args = {}) {
      const r = await post({ op: 'rpc', email: email(), fn, args });
      return r.error ? { data: null, error: { message: r.error } } : { data: r.data, error: null };
    },
    storage: {
      from: () => ({
        async upload(path) { await post({ op: 'upload', path }); return { error: null }; },
        async createSignedUrls(paths) { return { data: paths.map((p) => ({ path: p, signedUrl: 'data:text/plain,' + encodeURIComponent(p) })) }; },
      }),
    },
  };
}
