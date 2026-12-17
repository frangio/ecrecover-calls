// Renders the groups analysis/web/serve.py computes from the summary table: a ranked table of
// groups of verifiers or of consumers, each opening into its verifiers or consumers, and each of
// those into its selectors. A group's rows are fetched when it is first opened.
{
  const fmt = (n) => n.toLocaleString('en-US')
  const pct = (n, d) => (d ? (100 * n) / d : 0)
  const pctText = (v) => (v >= 10 ? v.toFixed(0) : v >= 0.1 ? v.toFixed(1) : v > 0 ? '<0.1' : '0') + '%'
  const short = (a) => (a && a.startsWith('0x') ? a.slice(0, 8) + '…' + a.slice(-4) : a || '')
  const addr = (a) => (a && a.startsWith('0x') ? `<a class="mono" href="https://etherscan.io/address/${a}" target="_blank" rel="noopener" title="${a}">${short(a)}</a>` : `<span class="muted">${a || ''}</span>`)
  const esc = (s) => String(s ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;')
  const isAddr = (s) => /^0x[0-9a-f]{40}$/.test(s)
  // The share sits in a fixed-width slot, so the counts line up on their last digit across rows.
  const blocksHtml = (n, d) => (n ? `${fmt(n)} <span class="muted pct">(${pctText(pct(n, d))})</span>` : '<span class="muted">0</span> <span class="pct"></span>')
  const KEY = { verifier: 'Verifier', consumer: 'Consumer' }

  const state = { view: 'verifier', sort: 'blocks', desc: true, q: '', rows: [], total: 0, open: new Set(), details: new Map() }
  let meta = {}, seq = 0

  const api = (path, params) => fetch(`api/${path}?${new URLSearchParams(params)}`).then((r) =>
    r.json().then((j) => { if (!r.ok) throw new Error(j.error); return j }))

  const nameHtml = (k) => (k.name ? `<span title="${esc(k.fqn)}">${esc(k.name)}</span>` : '<span class="muted">—</span>')
  // eth-labels name tags, one per line, with the label slugs on hover.
  const labelsHtml = (k) => {
    const tags = new Map()
    for (const l of k.labels) tags.set(l.name_tag || l.label, [...(tags.get(l.name_tag || l.label) || []), l.label])
    return [...tags].map(([t, slugs]) => `<span title="${esc(slugs.join(', '))}">${esc(t)}</span>`).join('<br>') || '<span class="muted">—</span>'
  }
  const chev = (key) => `<span class="chev">${state.open.has(key) ? '▾' : '▸'}</span>`

  const COLS = [
    { key: 'rank', label: 'Rank', num: true, html: (g) => fmt(g.rank) },
    { key: 'group', label: 'Group', html: (g) => chev('g:' + g.group) + (isAddr(g.group) ? addr(g.group) + (g.name ? ` <span class="muted">(${esc(g.name)})</span>` : '') : esc(g.group)) },
    { key: 'blocks', label: 'Blocks', num: true, html: (g) => blocksHtml(g.blocks, meta.blocks) },
    { key: 'recent', label: 'Last year', num: true, html: (g) => blocksHtml(g.recent, meta.recent_blocks) },
  ]

  // A selector's signature comes from the address's own verified code when it has one (its ABI, or
  // recompiling it); otherwise it lists other Sourcify functions with that selector, which can be
  // unrelated collisions, so they are marked and capped.
  function sigHtml(s) {
    if (!s.signatures.length) return '<span class="muted">—</span>'
    if (s.from_abi) return s.signatures.map(esc).join('<br>')
    const more = s.signatures.length > 3 ? `<br>+${s.signatures.length - 3} more` : ''
    return `<span class="muted" title="Not from this contract's verified code: other contracts' functions with this selector">? ${s.signatures.slice(0, 3).map(esc).join('<br>? ')}${more}</span>`
  }
  const note = (cls, text) => `<tr class="sub ${cls}"><td></td><td colspan="5" class="muted">${text}</td></tr>`
  function selectorRows(k) {
    return `<tr class="sub lvl2 subhead"><td></td><td>Selector</td><td colspan="2">Signature</td><td class="num">Blocks</td><td class="num">Last year</td></tr>` +
      k.selectors.map((s) => `<tr class="sub lvl2"><td></td><td class="mono">${esc(s.selector || '(empty)')}</td><td class="mono sig" colspan="2">${sigHtml(s)}</td>
        <td class="num">${blocksHtml(s.blocks, k.blocks)}</td><td class="num">${blocksHtml(s.recent, k.recent)}</td></tr>`).join('') +
      (k.selector_count > k.selectors.length ? note('lvl2', `Top ${fmt(k.selectors.length)} of ${fmt(k.selector_count)} selectors`) : '')
  }
  function keyRows(g) {
    const d = state.details.get(g.group)
    if (!d) return note('lvl1', 'Loading…')
    if (d.error) return note('lvl1', esc(d.error))
    return `<tr class="sub lvl1 subhead"><td></td><td>${KEY[state.view]}</td><td>Contract name</td><td>Etherscan Labels</td><td class="num">Blocks</td><td class="num">Last year</td></tr>` +
      d.keys.map((k) => {
        const key = `k:${g.group}|${k.key}`
        return `<tr class="sub lvl1 toggle ${state.open.has(key) ? 'open' : ''}" data-key="${esc(key)}"><td></td><td class="key">${chev(key)}${addr(k.key)}</td>
          <td>${nameHtml(k)}</td><td>${labelsHtml(k)}</td><td class="num">${blocksHtml(k.blocks, d.blocks)}</td><td class="num">${blocksHtml(k.recent, d.recent)}</td></tr>` +
          (state.open.has(key) ? selectorRows(k) : '')
      }).join('') +
      (d.key_count > d.keys.length ? note('lvl1', `Top ${fmt(d.keys.length)} of ${fmt(d.key_count)}`) : '')
  }

  function render() {
    document.getElementById('count').textContent = `${fmt(state.total)} groups`
    document.getElementById('head').innerHTML = COLS.map((c) => `<th class="${c.num ? 'num' : ''}" ${c.key === 'group' ? 'colspan="3"' : ''} data-key="${c.key}" ${state.sort === c.key ? `aria-sort="${state.desc ? 'descending' : 'ascending'}"` : ''}>${c.label}${state.sort === c.key ? (state.desc ? ' ↓' : ' ↑') : ''}</th>`).join('')
    document.getElementById('body').innerHTML = state.rows.map((g) => {
      const key = 'g:' + g.group
      return `<tr class="row toggle ${state.open.has(key) ? 'open' : ''}" data-key="${esc(key)}">${COLS.map((c) => `<td class="${c.num ? 'num' : ''} ${c.key === 'group' ? 'key' : ''}" ${c.key === 'group' ? 'colspan="3"' : ''}>${c.html(g)}</td>`).join('')}</tr>` +
        (state.open.has(key) ? keyRows(g) : '')
    }).join('')
    const more = document.getElementById('more')
    more.hidden = state.rows.length >= state.total
    more.textContent = `Show ${fmt(Math.min(200, state.total - state.rows.length))} more`
  }

  // Loads the first page of groups, or the next one; a newer request supersedes an older one.
  async function loadGroups(append) {
    const s = ++seq
    const r = await api('groups', { view: state.view, q: state.q, sort: state.sort, desc: state.desc ? 1 : 0, offset: append ? state.rows.length : 0 })
    if (s !== seq) return
    state.rows = append ? state.rows.concat(r.rows) : r.rows
    state.total = r.total
    render()
  }

  function loadDetails(group) {
    const view = state.view
    api('group', { view, group }).catch((err) => ({ error: err.message })).then((d) => {
      if (view === state.view) { state.details.set(group, d); render() }
    })
  }

  document.getElementById('head').addEventListener('click', (e) => {
    const k = e.target.closest('th')?.dataset.key
    if (!k) return
    state.desc = state.sort === k ? !state.desc : !['group', 'rank'].includes(k)
    state.sort = k
    loadGroups(false)
  })
  document.getElementById('body').addEventListener('click', (e) => {
    if (e.target.closest('a')) return
    const key = e.target.closest('tr.toggle')?.dataset.key
    if (!key) return
    if (state.open.has(key)) state.open.delete(key)
    else {
      state.open.add(key)
      const group = key.startsWith('g:') && key.slice(2)
      if (group && !state.details.has(group)) loadDetails(group)
    }
    render()
  })
  let typing
  document.getElementById('q').addEventListener('input', (e) => {
    clearTimeout(typing)
    typing = setTimeout(() => { state.q = e.target.value.trim(); loadGroups(false) }, 250)
  })
  document.getElementById('view').addEventListener('change', (e) => {
    state.view = e.target.value
    state.open.clear()
    state.details.clear()
    loadGroups(false)
  })
  document.getElementById('more').addEventListener('click', () => loadGroups(true))

  // Live reload: the server says when the group rules or the page's files change. New rules refetch
  // the groups and the open ones, keeping what is open; new code, or a restarted server, reloads.
  let started
  const events = new EventSource('api/events')
  events.addEventListener('hello', (e) => { if (started && started !== e.data) location.reload(); started = e.data })
  events.addEventListener('code', () => location.reload())
  events.addEventListener('rules', () => {
    const open = [...state.details.keys()].filter((g) => state.open.has('g:' + g))
    state.details.clear()
    loadGroups(false)
    open.forEach(loadDetails)
  })

  api('meta', {}).then((m) => {
    meta = m
    document.getElementById('scope').textContent = `Blocks ${fmt(m.first_block)} to ${fmt(m.last_block)}, ${fmt(m.blocks_with_calls)} of them with a call to 0x01. Last year: blocks ${fmt(m.recent_from)} to ${fmt(m.last_block)}, an estimate of the last 365 days at 12 seconds a block. Run, queries and rules are named in the repository's RUNS.md, analysis/summary.sh, analysis/pass_through.csv and analysis/groups.csv.`
    return loadGroups(false)
  })
}
