// Renders data/verifiers.json and data/totals.json, written by analysis/verifiers.sql, and
// data/names.json and data/signatures.json, written by analysis/sourcify_names.sql.
{
  const PAGE = 200
  const fmt = (n) => n.toLocaleString('en-US')
  const pct = (n, d) => (d ? (100 * n) / d : 0)
  const pctText = (v) => (v >= 10 ? v.toFixed(0) : v >= 0.1 ? v.toFixed(1) : v > 0 ? '<0.1' : '0') + '%'
  const short = (a) => (a && a.startsWith('0x') ? a.slice(0, 8) + '…' + a.slice(-4) : a || '')
  const addr = (a) => (a && a.startsWith('0x') ? `<a class="mono" href="https://etherscan.io/address/${a}" target="_blank" rel="noopener" title="${a}">${short(a)}</a>` : `<span class="muted">${a || ''}</span>`)
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;')

  const COLS = [
    { key: 'verifier', label: 'Verifier', get: (v) => v.verifier, html: (v) => `<span class="chev">${state.open === v.verifier ? '▾' : '▸'}</span>${addr(v.verifier)}` },
    { key: 'name', label: 'Contract name (Sourcify)', get: (v) => v.name, html: (v) => (v.name ? `<span title="${esc(v.fully_qualified_name)}">${esc(v.name)}</span>` : '<span class="muted">—</span>') },
    { key: 'calls', label: 'Calls', num: true, get: (v) => v.calls, html: (v, t) => `${fmt(v.calls)}<span class="bar" style="width:${Math.max(1, pct(v.calls, t.maxCalls) * 0.6)}px"></span>` },
    { key: 'pcalls', label: '% calls', num: true, get: (v) => v.calls, html: (v, t) => pctText(pct(v.calls, t.calls)) },
  ]

  const state = { sort: 'calls', desc: true, q: '', shown: PAGE, open: null }
  let all = [], totals = {}, sigs = new Map()

  function rows() {
    const q = state.q.toLowerCase()
    let r = all.filter((v) => !q || v.verifier.includes(q) || v.selectors?.some((s) => s.selector?.includes(q)))
    const col = COLS.find((c) => c.key === state.sort)
    r = r.slice().sort((a, b) => {
      const x = col.get(a), y = col.get(b)
      const c = typeof x === 'string' || typeof y === 'string' ? String(x ?? '').localeCompare(String(y ?? '')) : (x ?? -1) - (y ?? -1)
      return state.desc ? -c : c
    })
    return r
  }

  // One sub-row per selector of the calling frame. Its signature comes from the verifier's own
  // verified code when it has one (its ABI, or recompiling it); otherwise it lists other Sourcify
  // functions with that selector, which can be unrelated collisions, so they are marked and capped.
  function sigHtml(g) {
    if (!g) return '<span class="muted">—</span>'
    if (g.from_abi) return g.signatures.map(esc).join('<br>')
    const more = g.signatures.length > 3 ? `<br>+${g.signatures.length - 3} more` : ''
    return `<span class="muted" title="Not from this verifier's verified code: other contracts' functions with this selector">? ${g.signatures.slice(0, 3).map(esc).join('<br>? ')}${more}</span>`
  }
  function subrows(v) {
    return `<tr class="sub subhead"><td>Selector</td><td>Signature</td><td class="num">Calls</td><td></td></tr>` +
      (v.selectors || []).map((s) => `<tr class="sub"><td class="mono">${esc(s.selector || '(empty)')}</td>
        <td class="mono sig">${sigHtml(sigs.get(v.verifier + s.selector))}</td>
        <td class="num">${fmt(s.calls)} <span class="muted">(${pctText(pct(s.calls, v.calls))})</span></td><td></td></tr>`).join('')
  }

  function render() {
    const r = rows()
    const calls = r.reduce((n, v) => n + v.calls, 0)
    document.getElementById('count').textContent = `${fmt(r.length)} verifiers, ${fmt(calls)} calls (${pctText(pct(calls, totals.calls))})`
    document.getElementById('head').innerHTML = COLS.map((c) => `<th class="${c.num ? 'num' : ''}" data-key="${c.key}" ${state.sort === c.key ? `aria-sort="${state.desc ? 'descending' : 'ascending'}"` : ''}>${c.label}${state.sort === c.key ? (state.desc ? ' ↓' : ' ↑') : ''}</th>`).join('')
    const t = { calls: totals.calls, maxCalls: all[0]?.calls || 1 }
    document.getElementById('body').innerHTML = r.slice(0, state.shown).map((v) =>
      `<tr class="row ${state.open === v.verifier ? 'open' : ''}" data-v="${esc(v.verifier)}">${COLS.map((c) => `<td class="${c.num ? 'num' : ''}">${c.html(v, t)}</td>`).join('')}</tr>` +
      (state.open === v.verifier ? subrows(v) : '')).join('')
    const more = document.getElementById('more')
    more.hidden = r.length <= state.shown
    more.textContent = `Show ${Math.min(PAGE, r.length - state.shown)} more`
  }

  document.getElementById('head').addEventListener('click', (e) => {
    const k = e.target.closest('th')?.dataset.key
    if (!k) return
    state.desc = state.sort === k ? !state.desc : k !== 'verifier'
    state.sort = k
    render()
  })
  document.getElementById('body').addEventListener('click', (e) => {
    if (e.target.closest('a')) return
    const tr = e.target.closest('tr.row')
    if (!tr) return
    state.open = state.open === tr.dataset.v ? null : tr.dataset.v
    render()
  })
  document.getElementById('q').addEventListener('input', (e) => { state.q = e.target.value.trim(); state.shown = PAGE; render() })
  document.getElementById('more').addEventListener('click', () => { state.shown += PAGE; render() })

  const load = (f) => fetch(`data/${f}`, { cache: 'no-cache' }).then((r) => r.json())
  Promise.all([load('verifiers.json'), load('totals.json'), load('names.json'), load('signatures.json')]).then(([v, t, n, g]) => {
    totals = t[0]
    sigs = new Map(g.map((x) => [x.verifier + x.selector, x]))
    const names = new Map(n.map((x) => [x.verifier, x]))
    all = v.map((x) => ({ ...x, ...names.get(x.verifier) }))
    document.getElementById('scope').textContent = `Blocks ${fmt(totals.first_block)} to ${fmt(totals.last_block)}. Run and query are named in the repository's RUNS.md and analysis/verifiers.sql.`
    render()
  })
}
