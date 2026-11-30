import { router } from '@inertiajs/react'
import { type FormEvent, useEffect, useRef, useState } from 'react'
import type { ChipKind, SearchChip, SearchProps } from '../../types/search'

export const SEARCH_DEBOUNCE_MS = 200
export const ENCODING_RELOAD_MS = 400
// Query encoding is one Jev call; after this many reloads keyword results stay.
const MAX_ENCODING_RELOADS = 10
const MAX_QUERY_LENGTH = 200
const VISIT = { preserveState: true, preserveScroll: true }

const CHIP_STYLES: Record<ChipKind, string> = {
  filter: 'bg-gray-900 text-white',
  boost: 'bg-white text-gray-800 ring-1 ring-inset ring-gray-300',
  time: 'bg-gray-900 text-white',
}

const RELAXED_CHIP_STYLE = 'border border-dashed border-gray-400 bg-gray-50 text-gray-500'

function chipTitle(chip: SearchChip): string {
  if (chip.relaxed) return `Nothing matched ${chip.name.toLowerCase()}, so it only ranks items higher`
  switch (chip.kind) {
    case 'filter':
      return `Only items where ${chip.name.toLowerCase()}`
    case 'boost':
      return `Ranks items where ${chip.name.toLowerCase()} higher`
    case 'time':
      return `Only items with activity ${chip.name.toLowerCase()}`
    default: {
      const unreachable: never = chip.kind
      return unreachable
    }
  }
}

interface Props {
  search: SearchProps | null
  filterQuery: Record<string, string | string[]>
}

// Keystroke search on the feed: typing reloads the feed with `q` (no network
// call to Jev), Enter starts a Smart search. Chips show how the query was
// read; removing one searches again without it.
export default function FeedSearch({ search, filterQuery }: Props) {
  const [text, setText] = useState(search?.query ?? '')
  const [smartPosts, setSmartPosts] = useState(0)
  const { markSent, dropKeystrokeSearch } = useKeystrokeSearch(text, filterQuery)
  useHeldBackgroundVisits(smartPosts)
  const cancelEncodingReload = useEncodingReloads(search, smartPosts)

  function startSmart(event?: FormEvent) {
    event?.preventDefault()
    if (!text.trim()) return
    dropKeystrokeSearch()
    cancelEncodingReload()
    markSent(text)
    const removed = search && search.query === text ? search.removed : []
    router.post('/items/search', { ...filterQuery, q: text, removed }, {
      ...VISIT,
      onStart: () => setSmartPosts((count) => count + 1),
      onFinish: () => setSmartPosts((count) => count - 1),
    })
  }

  function removeChip(chip: SearchChip) {
    if (!search) return
    router.get('/items', { ...filterQuery, q: search.query, removed: [...search.removed, chip.key] }, VISIT)
  }

  return (
    <section aria-label="Search the feed" className="flex flex-col gap-2">
      <form role="search" onSubmit={startSmart} className="flex gap-2">
        <label htmlFor="feed-search" className="sr-only">
          Search the feed
        </label>
        <input
          id="feed-search"
          type="search"
          value={text}
          maxLength={MAX_QUERY_LENGTH}
          autoComplete="off"
          onChange={(event) => setText(event.target.value)}
          placeholder='Search: "angry Cora billing this week", "needs action now"'
          className="w-full rounded border border-gray-300 bg-white px-3 py-2 text-sm shadow-sm focus:border-gray-900 focus:outline-none"
        />
        <button type="submit" className="whitespace-nowrap rounded bg-gray-900 px-3 py-2 text-sm font-medium text-white">
          Smart search
        </button>
      </form>

      {search && <ChipList search={search} onRemove={removeChip} />}

      {search?.relaxed_notice && (
        <p role="status" className="text-sm text-gray-500">
          {search.relaxed_notice}
        </p>
      )}

      {search && <SmartInvite search={search} onAccept={() => startSmart()} />}
    </section>
  )
}

interface CancelToken {
  cancel: () => void
}

// Reloads the feed with the typed text once typing pauses. `markSent` records text that another visit
// already searches for, so no keystroke search follows for it.
function useKeystrokeSearch(text: string, filterQuery: Props['filterQuery']) {
  const sent = useRef(text)
  const timerRef = useRef<number | undefined>(undefined)
  const visit = useRef<CancelToken | null>(null)
  const filters = JSON.stringify(filterQuery)

  useEffect(() => {
    if (text === sent.current) return
    const timer = window.setTimeout(() => {
      timerRef.current = undefined
      if (text === sent.current) return
      sent.current = text
      const base = JSON.parse(filters) as Props['filterQuery']
      router.get('/items', text.trim() ? { ...base, q: text } : base, {
        ...VISIT,
        replace: true,
        onCancelToken: (token) => {
          visit.current = token
        },
        onFinish: () => {
          visit.current = null
        },
      })
    }, SEARCH_DEBOUNCE_MS)
    timerRef.current = timer
    return () => window.clearTimeout(timer)
  }, [text, filters])

  function markSent(query: string) {
    sent.current = query
  }

  // A keystroke visit carries no run_id, so the server would cancel the Smart run Enter starts.
  function dropKeystrokeSearch() {
    window.clearTimeout(timerRef.current)
    timerRef.current = undefined
    visit.current?.cancel()
    visit.current = null
  }

  return { markSent, dropKeystrokeSearch }
}

// Background visits sent during a Smart POST carry no run_id, or an older one. One that lands after the
// redirect would put its URL back and hide the new run, so none starts until the POST's page is applied.
function useHeldBackgroundVisits(smartPosts: number) {
  useEffect(() => {
    if (smartPosts === 0) return
    return router.on('before', ({ detail: { visit } }) => !visit.async)
  }, [smartPosts])
}

// Reloads the results while the query is being encoded, and returns a function that cancels the latest reload.
function useEncodingReloads(search: SearchProps | null, smartPosts: number) {
  const reloads = useRef(0)
  const visit = useRef<CancelToken | null>(null)

  useEffect(() => {
    reloads.current = 0
  }, [search?.query])

  // An encoding response that lands late would put back a URL without run_id and hide the run. The hold
  // above would drop the reload without a retry, so none is scheduled while a Smart POST is open.
  useEffect(() => {
    if (smartPosts > 0 || search?.encoding_status !== 'pending' || reloads.current >= MAX_ENCODING_RELOADS) return
    const timer = window.setTimeout(() => {
      reloads.current += 1
      router.reload({
        only: ['items', 'search'],
        onCancelToken: (token) => {
          visit.current = token
        },
      })
    }, ENCODING_RELOAD_MS)
    return () => window.clearTimeout(timer)
  }, [search, smartPosts])

  return () => visit.current?.cancel()
}

function ChipList({ search, onRemove }: { search: SearchProps; onRemove: (chip: SearchChip) => void }) {
  const pending = search.encoding_status === 'pending'
  if (search.chips.length === 0 && !pending) return null

  return (
    <ul aria-label="How your search was read" className="flex flex-wrap items-center gap-2 text-sm">
      {search.chips.map((chip) => (
        <Chip key={chip.key} chip={chip} onRemove={() => onRemove(chip)} />
      ))}
      {pending && (
        <li role="status" className="text-gray-500">
          Reading your search…
        </li>
      )}
    </ul>
  )
}

function Chip({ chip, onRemove }: { chip: SearchChip; onRemove: () => void }) {
  return (
    <li
      data-relaxed={chip.relaxed ? 'true' : undefined}
      className={`inline-flex items-center gap-1 rounded-full py-0.5 pr-1 pl-2.5 ${chip.relaxed ? RELAXED_CHIP_STYLE : CHIP_STYLES[chip.kind]}`}
    >
      <span title={chipTitle(chip)}>
        {chip.name}
        {chip.relaxed && <span className="sr-only"> (relaxed)</span>}
      </span>
      <button
        type="button"
        onClick={onRemove}
        aria-label={`Remove ${chip.name}${chip.relaxed ? ' (relaxed)' : ''}`}
        className="rounded-full px-1.5 leading-5 opacity-70 hover:opacity-100"
      >
        ×
      </button>
    </li>
  )
}

function SmartInvite({ search, onAccept }: { search: SearchProps; onAccept: () => void }) {
  const invite = search.invite_row
  if (!invite || invite.reason === 'encoding_pending' || search.run_id) return null

  return (
    <button
      type="button"
      onClick={onAccept}
      className="self-start rounded border border-dashed border-gray-300 px-3 py-1.5 text-left text-sm text-gray-700 hover:bg-gray-50"
    >
      {invite.reason === 'empty' ? 'No keyword matches. ' : 'Only a few matches. '}
      Press Enter to have Jev read the feed for “{search.query}”.
    </button>
  )
}
