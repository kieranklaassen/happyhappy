import { act, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { SearchProps } from '../../types/search'
import FeedSearch, { ENCODING_RELOAD_MS, SEARCH_DEBOUNCE_MS } from './feed-search'

const get = vi.fn()
const post = vi.fn()
const reload = vi.fn()
const on = vi.fn()

vi.mock('@inertiajs/react', () => ({
  router: {
    get: (...args: unknown[]) => get(...args),
    post: (...args: unknown[]) => post(...args),
    reload: (...args: unknown[]) => reload(...args),
    on: (...args: unknown[]) => on(...args),
  },
}))

function search(overrides: Partial<SearchProps> = {}): SearchProps {
  return {
    query: 'angry Cora billing this week',
    chips: [
      { key: 'anger', label: 'anger', kind: 'filter', name: 'Anger' },
      { key: 'product:cora', label: 'product', kind: 'boost', name: 'Product: cora' },
      { key: 'time', label: 'time', kind: 'time', name: 'This week' },
    ],
    relaxed_labels: [],
    relaxed_notice: null,
    removed: [],
    invite_row: null,
    encoding_status: 'cached',
    explicit_action: 'enter',
    run_id: null,
    ...overrides,
  }
}

describe('FeedSearch', () => {
  beforeEach(() => vi.useFakeTimers())
  afterEach(() => {
    vi.useRealTimers()
    vi.resetAllMocks()
  })

  it('searches as you type, once the typing pauses, keeping the feed filters', () => {
    render(<FeedSearch search={null} filterQuery={{ status: 'new' }} />)
    const input = screen.getByRole('searchbox', { name: 'Search the feed' })

    fireEvent.change(input, { target: { value: 'need' } })
    fireEvent.change(input, { target: { value: 'needs action now' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS - 1))
    expect(get).not.toHaveBeenCalled()

    act(() => vi.advanceTimersByTime(1))
    expect(get).toHaveBeenCalledTimes(1)
    expect(get).toHaveBeenCalledWith('/items', { status: 'new', q: 'needs action now' }, expect.objectContaining({ replace: true }))
  })

  it('clearing the box goes back to the plain feed', () => {
    render(<FeedSearch search={search()} filterQuery={{ status: 'new' }} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: '' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))

    expect(get).toHaveBeenCalledWith('/items', { status: 'new' }, expect.anything())
  })

  it('a filter that changes during the pause restarts it and is the one searched with', () => {
    const { rerender } = render(<FeedSearch search={null} filterQuery={{ status: 'new' }} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS - 1))
    rerender(<FeedSearch search={null} filterQuery={{ status: 'done' }} />)
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS - 1))
    expect(get).not.toHaveBeenCalled()

    act(() => vi.advanceTimersByTime(1))
    expect(get).toHaveBeenCalledTimes(1)
    expect(get).toHaveBeenCalledWith('/items', { status: 'done', q: 'needs action' }, expect.anything())
  })

  it('equal filters in a new object do not restart the pause', () => {
    const { rerender } = render(<FeedSearch search={null} filterQuery={{ status: 'new' }} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS - 1))
    rerender(<FeedSearch search={null} filterQuery={{ status: 'new' }} />)
    act(() => vi.advanceTimersByTime(1))

    expect(get).toHaveBeenCalledTimes(1)
  })

  it('typing that ends on the text already searched sends nothing', () => {
    render(<FeedSearch search={search({ query: 'billing' })} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'billing now' } })
    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'billing' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))

    expect(get).not.toHaveBeenCalled()
  })

  it('a keystroke search keeps the page state, scroll, and one history entry', () => {
    render(<FeedSearch search={null} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'billing' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))

    expect(get.mock.calls[0][2]).toMatchObject({ preserveState: true, preserveScroll: true, replace: true })
  })

  it('shows filter and boost chips, and removing one searches again without it', () => {
    render(<FeedSearch search={search({ removed: ['mood:grumpy'] })} filterQuery={{}} />)

    expect(screen.getByText('This week')).toHaveAttribute('title', 'Only items with activity this week')
    expect(screen.getByText('Product: cora')).toHaveAttribute('title', 'Ranks items where product: cora higher')
    fireEvent.click(screen.getByRole('button', { name: 'Remove Anger' }))

    expect(get).toHaveBeenCalledWith(
      '/items',
      { q: 'angry Cora billing this week', removed: ['mood:grumpy', 'anger'] },
      expect.objectContaining({ preserveState: true }),
    )
  })

  it('a relaxed filter shows the notice and a dimmed chip that can still be removed', () => {
    const relaxed = search({
      query: 'cora email',
      chips: [
        { key: 'product:cora', label: 'product', kind: 'filter', name: 'Product: cora' },
        { key: 'source:email', label: 'source', kind: 'filter', name: 'Source: email', relaxed: true },
      ],
      relaxed_labels: ['source:email'],
      relaxed_notice: 'Nothing matched Source: email; showing results without it.',
    })
    render(<FeedSearch search={relaxed} filterQuery={{}} />)

    expect(screen.getByRole('status')).toHaveTextContent('Nothing matched Source: email; showing results without it.')
    const chips = screen.getAllByRole('listitem')
    expect(chips[0]).not.toHaveAttribute('data-relaxed')
    expect(chips[1]).toHaveAttribute('data-relaxed', 'true')
    expect(chips[1]).toHaveTextContent('Source: email (relaxed)')
    expect(screen.getByText(/^Source: email/)).toHaveAttribute('title', 'Nothing matched source: email, so it only ranks items higher')

    fireEvent.click(screen.getByRole('button', { name: 'Remove Source: email (relaxed)' }))
    expect(get).toHaveBeenCalledWith('/items', { q: 'cora email', removed: ['source:email'] }, expect.objectContaining({ preserveState: true }))
  })

  it('no notice without relaxed filters', () => {
    render(<FeedSearch search={search()} filterQuery={{}} />)

    expect(screen.queryByRole('status')).not.toBeInTheDocument()
    expect(screen.queryByText(/relaxed/)).not.toBeInTheDocument()
  })

  it('Enter starts a Smart search with the query, filters, and removed chips', () => {
    render(<FeedSearch search={search({ removed: ['time'] })} filterQuery={{ status: 'new' }} />)

    fireEvent.submit(screen.getByRole('search'))

    expect(post).toHaveBeenCalledWith(
      '/items/search',
      { status: 'new', q: 'angry Cora billing this week', removed: ['time'] },
      expect.anything(),
    )
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))
    expect(get).not.toHaveBeenCalled()
  })

  it('typing then pressing Enter before the pause starts only the Smart search', () => {
    render(<FeedSearch search={search()} filterQuery={{ status: 'new' }} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action now' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS - 50))
    fireEvent.submit(screen.getByRole('search'))
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS * 2))

    expect(post).toHaveBeenCalledTimes(1)
    expect(post).toHaveBeenCalledWith('/items/search', { status: 'new', q: 'needs action now', removed: [] }, expect.anything())
    expect(get).not.toHaveBeenCalled()
  })

  it('filters that change after Enter do not search again for the text Enter sent', () => {
    const { rerender } = render(<FeedSearch search={null} filterQuery={{ status: 'new' }} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    fireEvent.submit(screen.getByRole('search'))
    rerender(<FeedSearch search={null} filterQuery={{ status: 'done' }} />)
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))

    expect(post).toHaveBeenCalledTimes(1)
    expect(get).not.toHaveBeenCalled()
  })

  it('Enter cancels a keystroke search still in flight so its response cannot land', () => {
    const cancel = vi.fn()
    get.mockImplementation((_url: string, _data: unknown, options: { onCancelToken?: (token: { cancel: () => void }) => void }) => {
      options.onCancelToken?.({ cancel })
    })
    render(<FeedSearch search={null} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))
    expect(get).toHaveBeenCalledTimes(1)
    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action now' } })
    fireEvent.submit(screen.getByRole('search'))
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS * 2))

    expect(cancel).toHaveBeenCalledTimes(1)
    expect(get).toHaveBeenCalledTimes(1)
    expect(post).toHaveBeenCalledWith('/items/search', { q: 'needs action now', removed: [] }, expect.anything())
  })

  it('reloads the results while the query is still being read', () => {
    render(<FeedSearch search={search({ chips: [], encoding_status: 'pending' })} filterQuery={{}} />)

    expect(screen.getByRole('status')).toHaveTextContent('Reading your search')
    act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS))
    expect(reload).toHaveBeenCalledWith(expect.objectContaining({ only: ['items', 'search'] }))
  })

  it('stops reloading after ten tries, and a new query gets ten more', () => {
    const pending = (query: string) => <FeedSearch search={search({ query, chips: [], encoding_status: 'pending' })} filterQuery={{}} />
    const { rerender } = render(pending('billing'))
    const reloadAndLand = (query: string) => {
      act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS))
      rerender(pending(query))
    }

    for (let tries = 0; tries < 12; tries++) reloadAndLand('billing')
    expect(reload).toHaveBeenCalledTimes(10)

    rerender(pending('refunds'))
    for (let tries = 0; tries < 12; tries++) reloadAndLand('refunds')
    expect(reload).toHaveBeenCalledTimes(20)
  })

  it('leaving the feed drops the waiting search and reload', () => {
    const { unmount } = render(<FeedSearch search={search({ chips: [], encoding_status: 'pending' })} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    unmount()
    act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS * 2))

    expect(get).not.toHaveBeenCalled()
    expect(reload).not.toHaveBeenCalled()
  })

  describe('Smart search while the query is still being read', () => {
    interface Visit {
      onStart?: () => void
      onFinish?: () => void
      onCancelToken?: (token: { cancel: () => void }) => void
    }
    const pending = () => search({ chips: [], encoding_status: 'pending' })
    const visits: Visit[] = []
    const wait = () => act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS * 2))
    const pressEnter = () => fireEvent.submit(screen.getByRole('search'))

    beforeEach(() => {
      visits.length = 0
      post.mockImplementation((_url: string, _data: unknown, options: Visit) => {
        visits.push(options)
        options.onStart?.()
      })
    })

    it('a reload still waiting at Enter does not run during the POST', () => {
      render(<FeedSearch search={pending()} filterQuery={{}} />)

      act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS - 1))
      pressEnter()
      wait()
      expect(reload).not.toHaveBeenCalled()

      // Success, error, and cancel all end in onFinish.
      act(() => visits[0].onFinish?.())
      wait()
      expect(reload).toHaveBeenCalledTimes(1)
    })

    it('Enter cancels a reload in flight, and one that lands anyway schedules no other until the POST finishes', () => {
      const cancel = vi.fn()
      reload.mockImplementation((options: Visit) => options.onCancelToken?.({ cancel }))
      const { rerender } = render(<FeedSearch search={pending()} filterQuery={{}} />)

      act(() => vi.advanceTimersByTime(ENCODING_RELOAD_MS))
      pressEnter()
      expect(cancel).toHaveBeenCalledTimes(1)
      // Newer Inertia clients keep the reload alive through the POST, so its response can still land.
      rerender(<FeedSearch search={pending()} filterQuery={{}} />)
      wait()
      expect(reload).toHaveBeenCalledTimes(1)

      act(() => visits[0].onFinish?.())
      wait()
      expect(reload).toHaveBeenCalledTimes(2)
    })

    it('pressing Enter twice waits for the second POST, whichever finish comes first', () => {
      render(<FeedSearch search={pending()} filterQuery={{}} />)

      pressEnter()
      pressEnter()
      act(() => visits[0].onFinish?.())
      wait()
      expect(reload).not.toHaveBeenCalled()

      act(() => visits[1].onFinish?.())
      wait()
      expect(reload).toHaveBeenCalledTimes(1)
    })

    it('holds back background visits, and only those, until the POST finishes', () => {
      const stop = vi.fn()
      on.mockReturnValue(stop)
      render(<FeedSearch search={search()} filterQuery={{}} />)
      expect(on).not.toHaveBeenCalled()

      pressEnter()
      expect(on).toHaveBeenCalledTimes(1)
      const [name, allows] = on.mock.calls[0]
      expect(name).toBe('before')
      expect(allows({ detail: { visit: { async: true } } })).toBe(false)
      expect(allows({ detail: { visit: { async: false } } })).toBe(true)
      expect(stop).not.toHaveBeenCalled()

      // Success, error, and cancel all end in onFinish.
      act(() => visits[0].onFinish?.())
      expect(stop).toHaveBeenCalledTimes(1)
      expect(on).toHaveBeenCalledTimes(1)
    })
  })

  it('invites a Smart search when keyword results are thin', () => {
    render(<FeedSearch search={search({ invite_row: { query: 'angry Cora billing', reason: 'weak' } })} filterQuery={{}} />)

    fireEvent.click(screen.getByRole('button', { name: /Jev read the feed for “angry Cora billing this week”/ }))

    expect(post).toHaveBeenCalledWith('/items/search', expect.objectContaining({ q: 'angry Cora billing this week' }), expect.anything())
  })

  it('invites a Smart search when no keyword matched', () => {
    render(<FeedSearch search={search({ invite_row: { query: 'angry Cora billing', reason: 'empty' } })} filterQuery={{}} />)

    expect(screen.getByRole('button', { name: /^No keyword matches\. Press Enter/ })).toBeInTheDocument()
  })

  it.each<[string, Partial<SearchProps>]>([
    ['the query is still being read', { invite_row: { query: 'angry Cora billing', reason: 'encoding_pending' } }],
    ['a Smart run is on the page', { invite_row: { query: 'angry Cora billing', reason: 'weak' }, run_id: 'run-1' }],
  ])('does not invite a Smart search while %s', (_name, overrides) => {
    render(<FeedSearch search={search(overrides)} filterQuery={{}} />)

    expect(screen.queryByRole('button', { name: /Jev read the feed/ })).not.toBeInTheDocument()
  })

  it('lists the chips ahead of the reading note, and drops the list when it has neither', () => {
    const { rerender } = render(<FeedSearch search={search({ encoding_status: 'pending' })} filterQuery={{}} />)

    const list = screen.getByRole('list', { name: 'How your search was read' })
    expect([...list.children].map((item) => item.textContent)).toEqual(['Anger×', 'Product: cora×', 'This week×', 'Reading your search…'])

    rerender(<FeedSearch search={search({ chips: [] })} filterQuery={{}} />)
    expect(screen.queryByRole('list')).not.toBeInTheDocument()
  })

  it('keeps focus on a chip and on the invite when the results reload', () => {
    const invite_row = { query: 'angry Cora billing', reason: 'weak' } as const
    const { rerender } = render(<FeedSearch search={search({ encoding_status: 'pending', invite_row })} filterQuery={{}} />)
    const reloaded = search({ invite_row, chips: search().chips.slice(1), relaxed_notice: 'Showing results without it.' })
    const remove = screen.getByRole('button', { name: 'Remove This week' })
    const invite = screen.getByRole('button', { name: /^Only a few matches\. Press Enter/ })

    remove.focus()
    rerender(<FeedSearch search={reloaded} filterQuery={{}} />)
    expect(remove).toHaveFocus()

    invite.focus()
    rerender(<FeedSearch search={search({ invite_row, chips: [] })} filterQuery={{}} />)
    expect(invite).toHaveFocus()
  })

  it('Enter in a blank box starts nothing', () => {
    render(<FeedSearch search={null} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: '   ' } })
    fireEvent.submit(screen.getByRole('search'))

    expect(post).not.toHaveBeenCalled()
  })

  it('Enter has nothing to cancel once the keystroke search has finished', () => {
    const cancel = vi.fn()
    get.mockImplementation(
      (_url: string, _data: unknown, options: { onCancelToken?: (token: { cancel: () => void }) => void; onFinish?: () => void }) => {
        options.onCancelToken?.({ cancel })
        options.onFinish?.()
      },
    )
    render(<FeedSearch search={null} filterQuery={{}} />)

    fireEvent.change(screen.getByRole('searchbox'), { target: { value: 'needs action' } })
    act(() => vi.advanceTimersByTime(SEARCH_DEBOUNCE_MS))
    expect(get).toHaveBeenCalledTimes(1)
    fireEvent.submit(screen.getByRole('search'))

    expect(cancel).not.toHaveBeenCalled()
    expect(post).toHaveBeenCalledTimes(1)
  })
})
