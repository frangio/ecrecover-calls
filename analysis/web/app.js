// Renders data/groups.json and data/totals.json, written by analysis/verifiers.sql, and
// data/names.json and data/signatures.json, written by analysis/sourcify_names.sql and
// analysis/method_ids.py. data/eth_labels.json is also written by analysis/verifiers.sql. Groups drill into their verifiers, verifiers into their selectors.
{
  const PAGE = 200
  const fmt = (n) => n.toLocaleString('en-US')
  const pct = (n, d) => (d ? (100 * n) / d : 0)
  const pctText = (v) => (v >= 10 ? v.toFixed(0) : v >= 0.1 ? v.toFixed(1) : v > 0 ? '<0.1' : '0') + '%'
  const short = (a) => (a && a.startsWith('0x') ? a.slice(0, 8) + '…' + a.slice(-4) : a || '')
  const addr = (a) => (a && a.startsWith('0x') ? `<a class="mono" href="https://etherscan.io/address/${a}" target="_blank" rel="noopener" title="${a}">${short(a)}</a>` : `<span class="muted">${a || ''}</span>`)
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;')
  const isAddr = (s) => /^0x[0-9a-f]{40}$/.test(s)
  const blocksHtml = (n, d) => `${fmt(n)} <span class="muted">(${pctText(pct(n, d))})</span>`

  const state = { sort: 'blocks', desc: true, q: '', shown: PAGE, open: new Set() }
  let all = [], totals = {}, sigs = new Map(), names = new Map(), ethLabels = new Map()

  const nameHtml = (a) => {
    const n = names.get(a)
    return n?.name ? `<span title="${esc(n.fully_qualified_name)}">${esc(n.name)}</span>` : '<span class="muted">—</span>'
  }
  // eth-labels name tags, one per line, with the label slug on hover.
  const labelsHtml = (a) => {
    const tags = new Map()
    for (const l of ethLabels.get(a) || []) tags.set(l.name_tag || l.label, [...(tags.get(l.name_tag || l.label) || []), l.label])
    return [...tags].map(([t, slugs]) => `<span title="${esc(slugs.join(', '))}">${esc(t)}</span>`).join('<br>') || '<span class="muted">—</span>'
  }
  // An address followed by its Sourcify contract name in parentheses, when it has one.
  const addrName = (a) => {
    const n = names.get(a)
    return addr(a) + (n?.name ? ` <span class="muted" title="${esc(n.fully_qualified_name)}">(${esc(n.name)})</span>` : '')
  }
  const chev = (key) => `<span class="chev">${state.open.has(key) ? '▾' : '▸'}</span>`

  const COLS = [
    { key: 'rank', label: 'Rank', num: true, get: (g) => g.rank, html: (g) => fmt(g.rank) },
    { key: 'group', label: 'Group', get: (g) => g.group, html: (g) => chev('g:' + g.group) + (isAddr(g.group) ? addrName(g.group) : esc(g.group)) },
    { key: 'blocks', label: 'Blocks', num: true, get: (g) => g.blocks, html: (g) => blocksHtml(g.blocks, totals.blocks) },
  ]

  function rows() {
    const q = state.q.toLowerCase()
    let r = all.filter((g) => !q || g.group.toLowerCase().includes(q) || g.verifiers.some((v) =>
      v.verifier.includes(q) || names.get(v.verifier)?.name?.toLowerCase().includes(q) || v.selectors?.some((s) => s.selector?.includes(q))))
    const col = COLS.find((c) => c.key === state.sort)
    r = r.slice().sort((a, b) => {
      const x = col.get(a), y = col.get(b)
      const c = typeof x === 'string' || typeof y === 'string' ? String(x ?? '').localeCompare(String(y ?? '')) : (x ?? -1) - (y ?? -1)
      return state.desc ? -c : c
    })
    return r
  }

  // A selector's signature comes from its verifier's own verified code when it has one (its ABI, or
  // recompiling it); otherwise it lists other Sourcify functions with that selector, which can be
  // unrelated collisions, so they are marked and capped.
  function sigHtml(g) {
    if (!g) return '<span class="muted">—</span>'
    if (g.from_abi) return g.signatures.map(esc).join('<br>')
    const more = g.signatures.length > 3 ? `<br>+${g.signatures.length - 3} more` : ''
    return `<span class="muted" title="Not from this verifier's verified code: other contracts' functions with this selector">? ${g.signatures.slice(0, 3).map(esc).join('<br>? ')}${more}</span>`
  }
  function selectorRows(v) {
    return `<tr class="sub lvl2 subhead"><td></td><td>Selector</td><td colspan="2">Signature</td><td class="num">Blocks</td></tr>` +
      (v.selectors || []).map((s) => `<tr class="sub lvl2"><td></td><td class="mono">${esc(s.selector || '(empty)')}</td><td class="mono sig" colspan="2">${sigHtml(sigs.get(v.verifier + s.selector))}</td>
        <td class="num">${blocksHtml(s.blocks, v.blocks)}</td></tr>`).join('')
  }
  function verifierRows(g) {
    return `<tr class="sub lvl1 subhead"><td></td><td>Verifier</td><td>Contract name</td><td>Etherscan Labels</td><td class="num">Blocks</td></tr>` +
      g.verifiers.map((v) => {
        const key = `v:${g.group}|${v.verifier}`
        return `<tr class="sub lvl1 toggle ${state.open.has(key) ? 'open' : ''}" data-key="${esc(key)}"><td></td><td class="key">${chev(key)}${addr(v.verifier)}</td>
          <td>${nameHtml(v.verifier)}</td><td>${labelsHtml(v.verifier)}</td><td class="num">${blocksHtml(v.blocks, g.blocks)}</td></tr>` +
          (state.open.has(key) ? selectorRows(v) : '')
      }).join('')
  }

  function render() {
    const r = rows()
    document.getElementById('count').textContent = `${fmt(r.length)} groups`
    document.getElementById('head').innerHTML = COLS.map((c) => `<th class="${c.num ? 'num' : ''}" ${c.key === 'group' ? 'colspan="3"' : ''} data-key="${c.key}" ${state.sort === c.key ? `aria-sort="${state.desc ? 'descending' : 'ascending'}"` : ''}>${c.label}${state.sort === c.key ? (state.desc ? ' ↓' : ' ↑') : ''}</th>`).join('')
    document.getElementById('body').innerHTML = r.slice(0, state.shown).map((g) => {
      const key = 'g:' + g.group
      return `<tr class="row toggle ${state.open.has(key) ? 'open' : ''}" data-key="${esc(key)}">${COLS.map((c) => `<td class="${c.num ? 'num' : ''} ${c.key === 'group' ? 'key' : ''}" ${c.key === 'group' ? 'colspan="3"' : ''}>${c.html(g)}</td>`).join('')}</tr>` +
        (state.open.has(key) ? verifierRows(g) : '')
    }).join('')
    const more = document.getElementById('more')
    more.hidden = r.length <= state.shown
    more.textContent = `Show ${Math.min(PAGE, r.length - state.shown)} more`
  }

  document.getElementById('head').addEventListener('click', (e) => {
    const k = e.target.closest('th')?.dataset.key
    if (!k) return
    state.desc = state.sort === k ? !state.desc : !['group', 'rank'].includes(k)
    state.sort = k
    render()
  })
  document.getElementById('body').addEventListener('click', (e) => {
    if (e.target.closest('a')) return
    const key = e.target.closest('tr.toggle')?.dataset.key
    if (!key) return
    state.open.has(key) ? state.open.delete(key) : state.open.add(key)
    render()
  })
  document.getElementById('q').addEventListener('input', (e) => { state.q = e.target.value.trim(); state.shown = PAGE; render() })
  document.getElementById('more').addEventListener('click', () => { state.shown += PAGE; render() })

  const load = (f) => fetch(`data/${f}`, { cache: 'no-cache' }).then((r) => r.json())
  Promise.all([load('groups.json'), load('totals.json'), load('names.json'), load('signatures.json'), load('eth_labels.json')]).then(([gs, t, n, s, el]) => {
    ethLabels = new Map(el.map((x) => [x.verifier, x.labels]))
    totals = t[0]
    sigs = new Map(s.map((x) => [x.verifier + x.selector, x]))
    names = new Map(n.map((x) => [x.verifier, x]))
    all = gs.map((g, i) => ({ ...g, rank: i + 1 }))
    document.getElementById('scope').textContent = `Blocks ${fmt(totals.first_block)} to ${fmt(totals.last_block)}. Run, query and group rules are named in the repository's RUNS.md, analysis/verifiers.sql and analysis/groups.csv.`
    render()
  })
}
