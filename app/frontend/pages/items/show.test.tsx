import { act, fireEvent, render, screen } from '@testing-library/react'
import { type ReactNode } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import ItemShow, { type ItemShowProps } from './show'

const patch = vi.fn()
const page = { url: '/items/7', props: { flash: {} as { notice?: string; alert?: string } } }

vi.mock('@inertiajs/react', () => ({
  Head: () => null,
  usePage: () => page,
  router: { patch: (...args: unknown[]) => patch(...args) },
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

function props(): ItemShowProps {
  return {
    item: {
      id: 7,
      author: 'dee_posts',
      author_name: null,
      author_email: null,
      permalink: 'https://x.com/dee_posts/status/1',
      source: { id: 2, name: 'X mentions', kind: 'x' },
      status: 'claimed',
      needs_review: true,
      overdue: true,
      claimed_by: 'Cursor',
      claimed_at: '2026-09-24T08:00:00Z',
      last_reported_at: null,
      last_message_at: '2026-09-24T10:00:00Z',
      anger_probability: 0.1,
      actionability: 0.2,
      actionability_band: 'fyi',
      labels: {
        product: { value: { id: 5, name: 'Sparkle', slug: 'sparkle', retired: false }, probability: 0.45, human_set: false },
        category: { value: { id: 6, name: 'other', retired: false }, probability: 0.5, human_set: true },
        sentiment: { value: 'neutral', probability: 0.7, human_set: false },
        relevant: { value: true, probability: 0.8, human_set: false },
      },
    },
    messages: [
      {
        id: 1,
        body: 'Trying out that new file organizer.',
        occurred_at: '2026-09-24T10:00:00Z',
        anger_probability: 0.1,
        author: 'Dee',
        author_role: 'customer',
        sentiment: 'neutral',
        classified: true,
      },
      {
        id: 2,
        body: 'Thanks Dee, we have shipped a fix.',
        occurred_at: '2026-09-24T10:30:00Z',
        anger_probability: 0.0,
        author: 'Kieran',
        author_role: 'team',
        sentiment: 'neutral',
        classified: true,
      },
    ],
    events: [
      { id: 1, kind: 'arrived', actor: { type: null, name: 'happyhappy' }, data: {}, created_at: '2026-09-24T10:00:00Z' },
      {
        id: 2,
        kind: 'corrected',
        actor: { type: 'User', name: 'Ana Every' },
        data: { label: 'category', from: 'bug', to: 'other' },
        created_at: '2026-09-24T10:05:00Z',
      },
    ],
    options: {
      products: [
        { id: 3, name: 'Cora', slug: 'cora', retired: false },
        { id: 5, name: 'Sparkle', slug: 'sparkle', retired: false },
      ],
      categories: [{ id: 6, name: 'other', retired: false }],
      sentiments: ['complaint', 'praise', 'question', 'neutral'],
      statuses: ['new', 'handled', 'dismissed'],
    },
    low_confidence_threshold: 0.6,
  }
}

describe('Item page', () => {
  beforeEach(() => {
    patch.mockClear()
    page.props.flash = {}
  })
  afterEach(() => vi.unstubAllGlobals())

  it('shows messages, badges, and the timeline in order with actor names', () => {
    render(<ItemShow {...props()} />)

    expect(screen.getByRole('heading', { level: 1, name: 'dee_posts' })).toBeInTheDocument()
    expect(screen.getByText('Trying out that new file organizer.')).toBeInTheDocument()
    expect(screen.getByText('Overdue')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Open original' })).toHaveAttribute('href', 'https://x.com/dee_posts/status/1')
    const entries = screen.getAllByRole('listitem').map((item) => item.textContent)
    const arrived = entries.findIndex((text) => text?.includes('Message arrived'))
    const corrected = entries.findIndex((text) => text?.includes('Ana Every · Changed category from bug to other'))
    expect(arrived).toBeGreaterThanOrEqual(0)
    expect(corrected).toBeGreaterThan(arrived)
  })

  it('labels team messages and leaves them out of the mood', () => {
    render(<ItemShow {...props()} />)

    const team = screen.getByText('Thanks Dee, we have shipped a fix.').closest('li')
    expect(team).toHaveTextContent('Every team')
    expect(team).toHaveTextContent('Not counted toward mood')
    const customer = screen.getByText('Trying out that new file organizer.').closest('li')
    expect(customer).not.toHaveTextContent('Every team')
    expect(customer).toHaveTextContent('Neutral · Anger 10%')
  })

  it('does not link a permalink that is not http', () => {
    const unsafe = props()
    unsafe.item.permalink = 'javascript:alert(1)'
    render(<ItemShow {...unsafe} />)

    expect(screen.queryByRole('link', { name: 'Open original' })).not.toBeInTheDocument()
  })

  it('flags low-confidence labels and marks human-set ones', () => {
    render(<ItemShow {...props()} />)

    expect(screen.getAllByText('Low confidence')).toHaveLength(1)
    expect(screen.getByText('Confidence 45%')).toBeInTheDocument()
    expect(screen.getByText('Human set')).toBeInTheDocument()
  })

  it('submits a product correction', () => {
    render(<ItemShow {...props()} />)

    const save = screen.getByRole('button', { name: 'Save product' })
    expect(screen.getByRole('button', { name: 'Save category' })).toBeDisabled()
    fireEvent.change(screen.getByLabelText('Correct product'), { target: { value: '3' } })
    fireEvent.click(save)

    expect(patch).toHaveBeenCalledWith('/items/7/labels', { label: 'product', value: '3' }, expect.any(Object))
  })

  it('confirms a label the classifier already got right', () => {
    render(<ItemShow {...props()} />)

    fireEvent.click(screen.getByRole('button', { name: 'Save product' }))

    expect(patch).toHaveBeenCalledWith('/items/7/labels', { label: 'product', value: '5' }, expect.any(Object))
  })

  it('changes status with the offered actions and warns about releasing the claim', () => {
    render(<ItemShow {...props()} />)

    expect(screen.getByText(/releases the agent’s claim/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Mark dismissed' }))

    expect(patch).toHaveBeenCalledWith('/items/7/status', { status: 'dismissed' }, { preserveScroll: true })
    expect(screen.getByRole('button', { name: 'Reopen' })).toBeInTheDocument()
  })

  it('surfaces flash notices and alerts', () => {
    page.props.flash = { notice: 'Product set to Cora.', alert: 'Lex is retired' }
    render(<ItemShow {...props()} />)

    expect(screen.getByRole('status')).toHaveTextContent('Product set to Cora.')
    expect(screen.getByRole('alert')).toHaveTextContent('Lex is retired')
  })

  it('shows the email of an author who has one', () => {
    const emailed = props()
    emailed.item.author_email = 'dee@example.com'
    render(<ItemShow {...emailed} />)

    expect(screen.getByText(/X · X mentions · dee@example\.com/)).toBeInTheDocument()
  })

  it('says when an author is unknown or a message is not classified yet', () => {
    const fresh = props()
    fresh.messages = [{ ...fresh.messages[0], author: null, sentiment: null, anger_probability: null, classified: false }]
    render(<ItemShow {...fresh} />)

    const message = screen.getByText('Trying out that new file organizer.').closest('li')
    expect(message).toHaveTextContent('Unknown author')
    expect(message).toHaveTextContent('Not classified yet')
    expect(message).not.toHaveTextContent('Anger')
  })

  it('says when no messages are stored', () => {
    render(<ItemShow {...props()} messages={[]} />)

    expect(screen.getByText('No messages stored for this item.')).toBeInTheDocument()
  })

  it('reveals more of a long thread as its end scrolls near', () => {
    let scrollNear = () => {}
    vi.stubGlobal(
      'IntersectionObserver',
      class {
        constructor(callback: (entries: { isIntersecting: boolean }[]) => void) {
          scrollNear = () => callback([{ isIntersecting: true }])
        }
        observe() {}
        disconnect() {}
      },
    )
    const long = props()
    long.messages = Array.from({ length: 41 }, (_, index) => ({ ...long.messages[0], id: index + 1, body: `Message ${index + 1}` }))
    render(<ItemShow {...long} events={[]} />)

    expect(screen.getByText('Message 40')).toBeInTheDocument()
    expect(screen.queryByText('Message 41')).not.toBeInTheDocument()

    act(() => scrollNear())
    expect(screen.getByText('Message 41')).toBeInTheDocument()
  })

  it('shows and preselects missing labels, and saves the one picked', () => {
    const unlabeled = props()
    unlabeled.item.labels = {
      product: { value: null, probability: null, human_set: false },
      category: { value: null, probability: null, human_set: false },
      sentiment: { value: null, probability: null, human_set: false },
      relevant: { value: false, probability: 0.9, human_set: false },
    }
    render(<ItemShow {...unlabeled} />)

    expect(screen.getByLabelText('Correct product')).toHaveDisplayValue('No product')
    expect(screen.getByLabelText('Correct category')).toHaveDisplayValue('No category')
    expect(screen.getByLabelText('Correct sentiment')).toHaveDisplayValue('Unclassified')
    expect(screen.getByLabelText('Correct relevance')).toHaveDisplayValue('Not relevant')
    for (const text of ['No product', 'No category', 'Unclassified', 'Not relevant']) {
      expect(screen.getByText(text, { selector: 'p' })).toBeInTheDocument()
    }
    expect(screen.queryByText('Low confidence')).not.toBeInTheDocument()

    fireEvent.change(screen.getByLabelText('Correct sentiment'), { target: { value: 'praise' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save sentiment' }))
    expect(patch).toHaveBeenCalledWith('/items/7/labels', { label: 'sentiment', value: 'praise' }, expect.any(Object))
  })

  it('marks a retired product and retired choices', () => {
    const retired = props()
    const lex = { id: 5, name: 'Lex', slug: 'lex', retired: true }
    retired.item.labels.product.value = lex
    retired.options.products = [lex]
    retired.options.categories = [{ id: 6, name: 'other', retired: true }]
    render(<ItemShow {...retired} />)

    expect(screen.getByRole('link', { name: 'Lex (retired)' })).toHaveAttribute('href', '/products/lex/overview')
    expect(screen.getByRole('option', { name: 'Lex (retired)' })).toBeInTheDocument()
    expect(screen.getByRole('option', { name: 'other (retired)' })).toBeInTheDocument()
  })

  it('cannot save a correction twice while it is being sent', () => {
    render(<ItemShow {...props()} />)
    const save = screen.getByRole('button', { name: 'Save product' })
    fireEvent.click(save)
    const visit = patch.mock.lastCall![2] as { onStart: () => void; onFinish: () => void }

    act(() => visit.onStart())
    expect(save).toBeDisabled()

    act(() => visit.onFinish())
    expect(save).toBeEnabled()
  })
})
