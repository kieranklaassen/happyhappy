import { Head, Link, router } from '@inertiajs/react'
import { type FormEvent, useState } from 'react'
import AppNav from '../../components/app-nav'
import ItemRow from '../../components/item-row'
import { useMoodStream } from '../../components/mood/use-mood-stream'
import FeedSearch from '../../components/search/feed-search'
import SmartResults from '../../components/search/smart-results'
import { anomalySummary, anomalyTag } from '../../lib/anomaly-format'
import { actionabilityLabel, sentimentLabel, sourceKindLabel, statusLabel } from '../../lib/feed-format'
import type { AnomalyProps } from '../../types/anomalies'
import type {
  ActionabilityBand,
  CategoryOption,
  FeedSort,
  ItemRowData,
  ItemStatus,
  ProductOption,
  Sentiment,
  SourceOption,
} from '../../types/items'
import type { SearchProps, SmartProps } from '../../types/search'

export interface FeedFilters {
  product?: string[]
  sentiment?: string[]
  category?: string[]
  status?: string[]
  source?: string[]
  source_kind?: string[]
  range?: string
  since?: string
  until?: string
  needs_review?: boolean
  overdue?: boolean
  relevance?: 'relevant' | 'not_relevant' | 'all'
  anomaly?: string
  actionability?: string[]
  min_actionability?: number
  sort?: FeedSort
}

export interface FeedProps {
  items: ItemRowData[]
  filters: FeedFilters
  pagination: { page: number; prev_page: number | null; next_page: number | null }
  options: {
    products: ProductOption[]
    categories: CategoryOption[]
    sources: SourceOption[]
    sentiments: Sentiment[]
    statuses: ItemStatus[]
    ranges: string[]
    actionability: ActionabilityBand[]
    sorts: FeedSort[]
  }
  anomalies: AnomalyProps[]
  search: SearchProps | null
  smart: SmartProps | null
  error: string | null
}

interface FormState {
  product: string
  sentiment: string
  category: string
  status: string
  source: string
  range: string
  relevance: string
  needs_review: boolean
  overdue: boolean
  anomaly: string
  actionability: string
  sort: string
}

const RANGE_LABELS: Record<string, string> = {
  '24h': 'Last 24 hours',
  '7d': 'Last 7 days',
  '30d': 'Last 30 days',
  '90d': 'Last 90 days',
}

function formState(filters: FeedFilters, products: ProductOption[]): FormState {
  const product = filters.product?.[0] ?? ''
  const bySlug = products.find((candidate) => candidate.slug === product)

  return {
    product: bySlug ? String(bySlug.id) : product,
    sentiment: filters.sentiment?.[0] ?? '',
    category: filters.category?.[0] ?? '',
    status: filters.status?.[0] ?? '',
    source: filters.source?.[0] ?? '',
    range: filters.range ?? '',
    relevance: filters.relevance ?? 'relevant',
    needs_review: Boolean(filters.needs_review),
    overdue: Boolean(filters.overdue),
    anomaly: filters.anomaly ?? '',
    actionability: filters.actionability?.[0] ?? '',
    sort: filters.sort ?? 'recent',
  }
}

export function toQuery(state: FormState): Record<string, string> {
  const query: Record<string, string> = {}
  for (const key of ['product', 'sentiment', 'category', 'status', 'source', 'range', 'actionability'] as const) {
    if (state[key]) query[key] = state[key]
  }
  if (state.relevance !== 'relevant') query.relevance = state.relevance
  if (state.needs_review) query.needs_review = '1'
  if (state.overdue) query.overdue = '1'
  if (state.anomaly) query.anomaly = state.anomaly
  if (state.sort !== 'recent') query.sort = state.sort
  return query
}

type AppliedQuery = Record<string, string | string[]>

// Links carry every filter the server applied, including ones the form cannot show.
function appliedQuery(filters: FeedFilters): AppliedQuery {
  const query: AppliedQuery = {}
  const relevantIsDefault = !filters.actionability?.includes('noise')
  for (const [key, value] of Object.entries(filters)) {
    if (key === 'sort' && value === 'recent') continue
    if (key === 'relevance' && value === 'relevant' && relevantIsDefault) continue
    if (Array.isArray(value)) query[key] = value.length === 1 ? value[0] : value
    else query[key] = value === true ? '1' : String(value)
  }
  return query
}

function pageHref(query: AppliedQuery, page: number) {
  const params = new URLSearchParams()
  for (const [key, value] of Object.entries(query)) {
    if (Array.isArray(value)) value.forEach((entry) => params.append(`${key}[]`, entry))
    else params.append(key, value)
  }
  params.append('page', String(page))
  return `/items?${params.toString()}`
}

function searchQuery(search: SearchProps): { q: string; removed?: string[] } {
  return search.removed.length > 0 ? { q: search.query, removed: search.removed } : { q: search.query }
}

function describe(anomaly: AnomalyProps): string {
  return `${anomalyTag(anomaly)}: ${anomalySummary(anomaly)}`
}

export function AnomalyBanner({ anomalies, filter }: { anomalies: AnomalyProps[]; filter?: string }) {
  const selected = filter && filter !== 'active' ? anomalies.find((anomaly) => String(anomaly.id) === filter) : undefined
  if (filter) {
    return (
      <p role="status" className="flex flex-wrap items-center justify-between gap-2 rounded bg-amber-50 px-4 py-3 text-sm text-amber-900">
        <span>
          {filter === 'active'
            ? 'Showing items behind the active anomalies.'
            : selected
              ? `Showing items behind: ${describe(selected)}`
              : `Showing items behind anomaly ${filter}.`}
        </span>
        <Link href="/items" className="font-medium underline">
          Show the whole feed
        </Link>
      </p>
    )
  }
  if (anomalies.length === 0) return null
  const tone = anomalies.some((anomaly) => anomaly.polarity === 'negative') ? 'bg-amber-50 text-amber-900' : 'bg-green-50 text-green-900'

  return (
    <section aria-label="Active anomalies" className={`rounded px-4 py-3 text-sm ${tone}`}>
      <p className="flex flex-wrap items-center justify-between gap-2">
        <strong className="font-semibold">
          {anomalies.length === 1 ? '1 anomaly is active' : `${anomalies.length} anomalies are active`}
        </strong>
        <Link href="/items?anomaly=active" className="font-medium underline">
          Show their items
        </Link>
      </p>
      <ul className="mt-1 list-disc pl-5">
        {anomalies.slice(0, 3).map((anomaly) => (
          <li key={anomaly.id}>
            <Link href={`/items?anomaly=${anomaly.id}`} className="hover:underline">
              {describe(anomaly)}
            </Link>
          </li>
        ))}
      </ul>
    </section>
  )
}

type SelectKey = Exclude<keyof FormState, 'needs_review' | 'overdue' | 'anomaly'>

interface SelectOption {
  value: string
  label: string
}

function option(value: string, label: string): SelectOption {
  return { value, label }
}

function retirableOption({ id, name, retired }: ProductOption | CategoryOption): SelectOption {
  return option(String(id), retired ? `${name} (retired)` : name)
}

function filterSelects(options: FeedProps['options']): { key: SelectKey; label: string; options: SelectOption[] }[] {
  return [
    {
      key: 'product',
      label: 'Product',
      options: [option('', 'All products'), option('none', 'No product'), ...options.products.map(retirableOption)],
    },
    {
      key: 'sentiment',
      label: 'Sentiment',
      options: [option('', 'All sentiments'), ...options.sentiments.map((value) => option(value, sentimentLabel(value)))],
    },
    {
      key: 'category',
      label: 'Category',
      options: [option('', 'All categories'), ...options.categories.map(retirableOption)],
    },
    {
      key: 'status',
      label: 'Status',
      options: [option('', 'All statuses'), ...options.statuses.map((value) => option(value, statusLabel(value)))],
    },
    {
      key: 'source',
      label: 'Source',
      options: [
        option('', 'All sources'),
        ...options.sources.map(({ id, kind, name }) => option(String(id), `${sourceKindLabel(kind)}: ${name}`)),
      ],
    },
    {
      key: 'range',
      label: 'Time range',
      options: [option('', 'Any time'), ...options.ranges.map((value) => option(value, RANGE_LABELS[value] ?? value))],
    },
    {
      key: 'actionability',
      label: 'Actionability',
      options: [option('', 'Any (noise hidden)'), ...options.actionability.map((value) => option(value, actionabilityLabel(value)))],
    },
    {
      key: 'sort',
      label: 'Sort',
      options: options.sorts.map((value) => option(value, value === 'actionability' ? 'Most actionable first' : 'Most recent first')),
    },
    {
      key: 'relevance',
      label: 'Relevance',
      options: [option('relevant', 'Relevant only'), option('not_relevant', 'Not relevant only'), option('all', 'Everything')],
    },
  ]
}

interface FilterCheckboxProps {
  label: string
  checked: boolean
  onChange: (checked: boolean) => void
}

function FilterCheckbox({ label, checked, onChange }: FilterCheckboxProps) {
  return (
    <label className="flex items-center gap-2 py-1.5 text-sm text-gray-700">
      <input
        type="checkbox"
        checked={checked}
        onChange={(e) => onChange(e.target.checked)}
        className="rounded border-gray-300"
      />
      {label}
    </label>
  )
}

interface FilterFormProps {
  form: FormState
  options: FeedProps['options']
  onChange: <K extends keyof FormState>(key: K, value: FormState[K]) => void
  onSubmit: (event: FormEvent) => void
}

function FilterForm({ form, options, onChange, onSubmit }: FilterFormProps) {
  return (
    <form
      onSubmit={onSubmit}
      aria-label="Filter the feed"
      className="flex flex-wrap items-end gap-3 rounded border border-gray-200 bg-white p-4"
    >
      {filterSelects(options).map((select) => (
        <label key={select.key} className="flex flex-col gap-1 text-xs font-medium text-gray-700">
          {select.label}
          <select
            className="rounded border border-gray-300 bg-white py-1.5 pr-8 pl-2 text-sm"
            value={form[select.key]}
            onChange={(e) => onChange(select.key, e.target.value)}
          >
            {select.options.map(({ value, label }) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </label>
      ))}

      <FilterCheckbox
        label="Needs review"
        checked={form.needs_review}
        onChange={(checked) => onChange('needs_review', checked)}
      />
      <FilterCheckbox label="Overdue" checked={form.overdue} onChange={(checked) => onChange('overdue', checked)} />
      <FilterCheckbox
        label="In an active anomaly"
        checked={form.anomaly !== ''}
        onChange={(checked) => onChange('anomaly', checked ? 'active' : '')}
      />

      <div className="flex gap-2">
        <button type="submit" className="rounded bg-gray-900 px-3 py-1.5 text-sm font-medium text-white">
          Apply filters
        </button>
        <Link href="/items" className="rounded px-3 py-1.5 text-sm text-gray-700 hover:bg-gray-100">
          Clear
        </Link>
      </div>
    </form>
  )
}

function FeedResults({ items, search, error }: Pick<FeedProps, 'items' | 'search' | 'error'>) {
  if (error) {
    return (
      <p role="alert" className="rounded bg-red-50 px-4 py-3 text-sm text-red-700">
        {error}
      </p>
    )
  }
  if (items.length === 0) {
    return (
      <section aria-labelledby="empty-feed" className="rounded border border-dashed border-gray-300 p-8 text-center">
        <h2 id="empty-feed" className="text-base font-semibold text-gray-900">
          {search ? `Nothing in the feed matches “${search.query}”` : 'No items match these filters'}
        </h2>
        <p className="mt-1 text-sm text-gray-600">
          {search
            ? 'Press Enter to have Jev read the feed for it, remove a chip, or widen the filters.'
            : 'Try a wider time range or clear the filters. New messages appear here once a source delivers them.'}
        </p>
      </section>
    )
  }

  return (
    <section aria-labelledby="feed-items">
      <h2 id="feed-items" className={search ? 'mb-2 text-sm font-medium text-gray-700' : 'sr-only'}>
        {search ? 'Best matches' : 'Items'}
      </h2>
      <ul className="rounded border border-gray-200 bg-white">
        {items.map((item) => (
          <ItemRow key={item.id} item={item} />
        ))}
      </ul>
    </section>
  )
}

function Pagination({ pagination, query }: { pagination: FeedProps['pagination']; query: AppliedQuery }) {
  const { page, prev_page, next_page } = pagination
  if (!prev_page && !next_page) return null

  return (
    <nav aria-label="Pagination" className="flex items-center justify-between text-sm">
      {prev_page ? (
        <Link href={pageHref(query, prev_page)} className="text-blue-700 underline">
          Newer
        </Link>
      ) : (
        <span />
      )}
      <span className="text-gray-500">Page {page}</span>
      {next_page ? (
        <Link href={pageHref(query, next_page)} className="text-blue-700 underline">
          Older
        </Link>
      ) : (
        <span />
      )}
    </nav>
  )
}

const LIVE_PROPS = ['items', 'anomalies']

export default function ItemsIndex({ items, filters, pagination, options, anomalies, search, smart, error }: FeedProps) {
  useMoodStream(LIVE_PROPS)
  const [form, setForm] = useState(() => formState(filters, options.products))
  const query = appliedQuery(filters)
  const selectedProduct = options.products.find((product) => String(product.id) === form.product)

  function update<K extends keyof FormState>(key: K, value: FormState[K]) {
    setForm((current) => ({ ...current, [key]: value }))
  }

  function submit(event: FormEvent) {
    event.preventDefault()
    router.get('/items', { ...toQuery(form), ...(search && searchQuery(search)) }, { preserveScroll: true })
  }

  return (
    <>
      <Head title="Feed" />
      <AppNav />
      <main className="mx-auto flex max-w-6xl flex-col gap-6 px-6 py-8">
        <header className="flex flex-wrap items-baseline justify-between gap-2">
          <h1 className="text-2xl font-bold tracking-tight text-gray-900">Feed</h1>
          {selectedProduct && (
            <Link href={`/products/${selectedProduct.slug}/overview`} className="text-sm text-blue-700 underline">
              {selectedProduct.name} overview
            </Link>
          )}
        </header>

        <AnomalyBanner anomalies={anomalies} filter={filters.anomaly} />

        <FeedSearch search={search} filterQuery={query} />

        <FilterForm form={form} options={options} onChange={update} onSubmit={submit} />

        {smart && <SmartResults smart={smart} />}

        <FeedResults items={items} search={search} error={error} />

        <Pagination pagination={pagination} query={query} />
      </main>
    </>
  )
}
