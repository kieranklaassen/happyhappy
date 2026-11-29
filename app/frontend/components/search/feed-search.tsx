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
  const sent = useRef(search?.query ?? '')
  const reloads = useRef(0)
  const keystrokeTimer = useRef<number | undefined>(undefined)
  const keystrokeVisit = useRef<{ cancel: () => void } | null>(null)
  const encodingVisit = useRef<{ cancel: () => void } | null>(null)
  const [smartPosts, setSmartPosts] = useState(0)
  const filters = JSON.stringify(filterQuery)

  useEffect(() => {
    if (text === sent.current) return
    const timer = window.setTimeout(() => {
      keystrokeTimer.current = undefined
      if (text === sent.current) return
      sent.current = text
      const base = JSON.parse(filters) as Props['filterQuery']
      router.get('/items', text.trim() ? { ...base, q: text } : base, {
        ...VISIT,
        replace: true,
        onCancelToken: (token) => {
          keystrokeVisit.current = token
        },
        onFinish: () => {
          keystrokeVisit.current = null
        },
      })
    }, SEARCH_DEBOUNCE_MS)
    keystrokeTimer.current = timer
    return () => window.clearTimeout(timer)
  }, [text, filters])

  // A keystroke visit carries no run_id, so the server would cancel the Smart run Enter starts.
  function dropKeystrokeSearch() {
    window.clearTimeout(keystrokeTimer.current)
    keystrokeTimer.current = undefined
    keystrokeVisit.current?.cancel()
    keystrokeVisit.current = null
  }

  useEffect(() => {
    reloads.current = 0
  }, [search?.query])

  // Background visits sent during a Smart POST carry no run_id, or an older one. One that lands after the
  // redirect would put its URL back and hide the new run, so none starts until the POST's page is applied.
  useEffect(() => {
    if (smartPosts === 0) return
    return router.on('before', ({ detail: { visit } }) => !visit.async)
  }, [smartPosts])

  // An encoding response that lands late would put back a URL without run_id and hide the run. The hold
  // above would drop the reload without a retry, so none is scheduled while a Smart POST is open.
  useEffect(() => {
    if (smartPosts > 0 || search?.encoding_status !== 'pending' || reloads.current >= MAX_ENCODING_RELOADS) return
    const timer = window.setTimeout(() => {
      reloads.current += 1
      router.reload({
        only: ['items', 'search'],
        onCancelToken: (token) => {
          encodingVisit.current = token
        },
      })
    }, ENCODING_RELOAD_MS)
    return () => window.clearTimeout(timer)
  }, [search, smartPosts])

  function startSmart(event?: FormEvent) {
    event?.preventDefault()
    if (!text.trim()) return
    dropKeystrokeSearch()
    encodingVisit.current?.cancel()
    sent.current = text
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
