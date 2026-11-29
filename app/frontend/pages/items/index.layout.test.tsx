import { fireEvent, render, screen, within } from '@testing-library/react'
import { type ReactNode } from 'react'
import { describe, expect, it, vi } from 'vitest'
import { anomaly } from '../../test/anomaly-fixture'
import type { ItemRowData } from '../../types/items'
import type { SearchProps } from '../../types/search'
import ItemsIndex, { type FeedProps } from './index'

vi.mock('@inertiajs/react', () => ({
  Head: () => null,
  usePage: () => ({ url: '/items' }),
  usePoll: vi.fn(),
  router: { get: vi.fn(), reload: vi.fn() },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

vi.mock('@rails/actioncable', () => ({
  createConsumer: () => ({
    subscriptions: { create: () => ({ unsubscribe: vi.fn() }) },
    disconnect: vi.fn(),
  }),
}))

const row: ItemRowData = {
  id: 7,
  excerpt: 'Cora deleted half my inbox.',
  author: 'ana_customer',
  source: { id: 1, name: 'Community Slack', kind: 'slack' },
  product: { id: 3, name: 'Cora', slug: 'cora', retired: false },
  category: { id: 4, name: 'bug', retired: false },
  sentiment: 'complaint',
  status: 'new',
  relevant: true,
  needs_review: false,
  overdue: false,
  claimed_by: null,
  anger_probability: 0.86,
  actionability: 0.91,
  actionability_band: 'act_now',
  last_message_at: '2026-09-24T10:00:00Z',
}

const search: SearchProps = {
  query: 'angry Cora',
  chips: [],
  removed: [],
  relaxed_labels: [],
  relaxed_notice: null,
  invite_row: null,
  encoding_status: 'cached',
  explicit_action: 'enter',
  run_id: null,
}

function props(overrides: Partial<FeedProps> = {}): FeedProps {
  return {
    items: [row],
    filters: { relevance: 'relevant' },
    pagination: { page: 1, prev_page: null, next_page: null },
    options: {
      products: [{ id: 3, name: 'Cora', slug: 'cora', retired: false }],
      categories: [{ id: 4, name: 'bug', retired: false }],
      sources: [{ id: 1, name: 'Community Slack', kind: 'slack' }],
      sentiments: ['complaint', 'praise'],
      statuses: ['new', 'claimed', 'handled'],
      ranges: ['24h', '7d'],
      actionability: ['act_now', 'noise'],
      sorts: ['recent', 'actionability'],
    },
    anomalies: [],
    search: null,
    smart: null,
    error: null,
    ...overrides,
  }
}

describe('Feed page layout', () => {
  it('shows the header, anomalies, search, filters, results, and pagination in order', () => {
    render(<ItemsIndex {...props({ anomalies: [anomaly()], pagination: { page: 2, prev_page: 1, next_page: 3 } })} />)

    const parts = [
      screen.getByRole('heading', { level: 1, name: 'Feed' }),
      screen.getByRole('region', { name: 'Active anomalies' }),
      screen.getByRole('searchbox', { name: 'Search the feed' }),
      screen.getByRole('form', { name: 'Filter the feed' }),
      screen.getByRole('region', { name: 'Items' }),
      screen.getByRole('navigation', { name: 'Pagination' }),
    ]
    const main = screen.getByRole('main')
    const children = parts.map((part) => [...main.children].findIndex((child) => child.contains(part)))
    expect(children).toEqual([0, 1, 2, 3, 4, 5])
    expect(main.children).toHaveLength(6)
  })

  it('follows the unsubmitted product choice in the overview link', () => {
    render(<ItemsIndex {...props()} />)
    expect(screen.queryByRole('link', { name: 'Cora overview' })).not.toBeInTheDocument()

    fireEvent.change(screen.getByRole('combobox', { name: 'Product' }), { target: { value: '3' } })
    expect(screen.getByRole('link', { name: 'Cora overview' })).toHaveAttribute('href', '/products/cora/overview')

    fireEvent.change(screen.getByRole('combobox', { name: 'Product' }), { target: { value: 'none' } })
    expect(screen.queryByRole('link', { name: 'Cora overview' })).not.toBeInTheDocument()
  })
})

describe('Feed filter form', () => {
  it('orders its controls and clears to the whole feed', () => {
    render(<ItemsIndex {...props()} />)

    const form = screen.getByRole('form', { name: 'Filter the feed' })
    expect(form).toHaveClass('flex flex-wrap items-end gap-3 rounded border border-gray-200 bg-white p-4', { exact: true })
    expect([...form.querySelectorAll('select, input, button, a')].map((control) => control.tagName)).toEqual([
      ...Array<string>(9).fill('SELECT'),
      ...Array<string>(3).fill('INPUT'),
      'BUTTON',
      'A',
    ])
    expect(within(form).getAllByRole('checkbox').map((box) => box.closest('label')?.textContent)).toEqual([
      'Needs review',
      'Overdue',
      'In an active anomaly',
    ])
    expect(within(form).getByRole('link', { name: 'Clear' })).toHaveAttribute('href', '/items')
  })

  it('keeps the same form and choices when the results change', () => {
    const { rerender } = render(<ItemsIndex {...props()} />)
    const select = screen.getByRole('combobox', { name: 'Sentiment' })
    fireEvent.change(select, { target: { value: 'praise' } })

    rerender(<ItemsIndex {...props({ items: [], error: 'Not valid.' })} />)

    expect(screen.getByRole('combobox', { name: 'Sentiment' })).toBe(select)
    expect(select).toHaveValue('praise')
  })
})

describe('Feed results', () => {
  it('hides the list heading visually outside a search', () => {
    render(<ItemsIndex {...props()} />)

    const region = screen.getByRole('region', { name: 'Items' })
    expect(within(region).getByRole('heading', { level: 2 })).toHaveClass('sr-only', { exact: true })
    expect(within(region).getAllByRole('listitem')).toHaveLength(1)
  })

  it('shows the list heading during a search', () => {
    render(<ItemsIndex {...props({ search })} />)

    const region = screen.getByRole('region', { name: 'Best matches' })
    expect(within(region).getByRole('heading', { level: 2 })).toHaveClass('mb-2 text-sm font-medium text-gray-700', { exact: true })
  })

  it.each<[string, SearchProps | null, string, string]>([
    [
      'the filters',
      null,
      'No items match these filters',
      'Try a wider time range or clear the filters. New messages appear here once a source delivers them.',
    ],
    [
      'the search',
      search,
      'Nothing in the feed matches “angry Cora”',
      'Press Enter to have Jev read the feed for it, remove a chip, or widen the filters.',
    ],
  ])('explains an empty feed in terms of %s', (_name, current, title, hint) => {
    render(<ItemsIndex {...props({ items: [], search: current })} />)

    expect(screen.getByRole('region', { name: title })).toHaveTextContent(`${title}${hint}`)
    expect(within(screen.getByRole('main')).queryByRole('list')).not.toBeInTheDocument()
  })

  it('shows an error instead of items', () => {
    render(<ItemsIndex {...props({ error: 'Not valid.', search })} />)

    expect(screen.getByRole('alert')).toHaveTextContent('Not valid.')
    expect(screen.queryByRole('region', { name: 'Best matches' })).not.toBeInTheDocument()
    expect(screen.queryByRole('link', { name: /cora deleted/i })).not.toBeInTheDocument()
  })
})

describe('Feed pagination', () => {
  it('is absent when there is only one page', () => {
    render(<ItemsIndex {...props()} />)

    expect(screen.queryByRole('navigation', { name: 'Pagination' })).not.toBeInTheDocument()
  })

  it.each([
    ['first', { page: 1, prev_page: null, next_page: 2 }, ['', 'Page 1', 'Older'], ['SPAN', 'SPAN', 'A']],
    ['middle', { page: 2, prev_page: 1, next_page: 3 }, ['Newer', 'Page 2', 'Older'], ['A', 'SPAN', 'A']],
    ['last', { page: 3, prev_page: 2, next_page: null }, ['Newer', 'Page 3', ''], ['A', 'SPAN', 'SPAN']],
  ])('holds its three columns on the %s page', (_name, pagination, text, tags) => {
    render(<ItemsIndex {...props({ pagination })} />)

    const children = [...screen.getByRole('navigation', { name: 'Pagination' }).children]
    expect(children.map((child) => child.textContent)).toEqual(text)
    expect(children.map((child) => child.tagName)).toEqual(tags)
  })

  it('stays below an error or an empty feed', () => {
    const pagination = { page: 2, prev_page: 1, next_page: null }
    const { rerender } = render(<ItemsIndex {...props({ items: [], pagination })} />)
    expect(screen.getByRole('link', { name: 'Newer' })).toHaveAttribute('href', '/items?page=1')

    rerender(<ItemsIndex {...props({ error: 'Not valid.', pagination })} />)
    expect(screen.getByRole('link', { name: 'Newer' })).toHaveAttribute('href', '/items?page=1')
  })

  it('writes list, scalar, and encoded values in filter order with the page last', () => {
    const filters = { status: ['new', 'claimed'], product: ['3'], since: '2026-09-01T00:00:00+02:00', overdue: true }
    render(<ItemsIndex {...props({ filters, pagination: { page: 1, prev_page: null, next_page: 2 } })} />)

    expect(screen.getByRole('link', { name: 'Older' })).toHaveAttribute(
      'href',
      '/items?status%5B%5D=new&status%5B%5D=claimed&product=3&since=2026-09-01T00%3A00%3A00%2B02%3A00&overdue=1&page=2',
    )
  })
})
