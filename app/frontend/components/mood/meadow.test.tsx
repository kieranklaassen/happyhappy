import { act, fireEvent, render, screen, within } from '@testing-library/react'
import { type ComponentProps, type ReactNode } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import Meadow, { loudest } from './meadow'
import type { MoodCharacter, MoodGroup } from '../../types/mood'

vi.mock('@inertiajs/react', () => ({
  Link: ({ href, children, ...rest }: { href: string; children: ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}))

// Records whose picture is asked for, then draws the real one.
const { drew } = vi.hoisted(() => ({ drew: vi.fn<(seed: string) => void>() }))

vi.mock('./character', async (importActual) => {
  const actual = await importActual<typeof import('./character')>()
  const Actual = actual.default
  return {
    ...actual,
    default: (props: ComponentProps<typeof Actual>) => {
      drew(props.seed)
      return <Actual {...props} />
    },
  }
})

afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

function person(overrides: Partial<MoodCharacter>): MoodCharacter {
  return {
    key: 'k',
    seed: 'abc',
    item_id: 1,
    name: 'Ana',
    handle: '@ana',
    mood: 'meh',
    sentiment: 'neutral',
    anger: 0.1,
    source_kind: 'slack',
    status: 'new',
    threads: 1,
    excerpt: 'Hello there',
    last_message_at: new Date().toISOString(),
    mended: false,
    ...overrides,
  }
}

const counts = { beaming: 1, content: 0, relieved: 0, meh: 0, grumpy: 0, furious: 1, pending: 0 }

function group(characters: MoodCharacter[]): MoodGroup {
  return { product: { slug: 'cora', name: 'Cora', retired: false }, mood: 'meh', counts, overflow: 0, characters }
}

describe('loudest', () => {
  it('picks the angriest furious customer, else the first beaming one', () => {
    const calm = person({ key: 'a', mood: 'beaming' })
    const loud = person({ key: 'b', mood: 'furious', anger: 0.99 })
    const louder = person({ key: 'c', mood: 'furious', anger: 0.85 })

    expect(loudest([calm, louder, loud])?.key).toBe('b')
    expect(loudest([person({ key: 'd' }), calm])?.key).toBe('a')
    expect(loudest([person({ key: 'e' })])).toBeNull()
  })
})

describe('Meadow', () => {
  it('names the product and describes each customer for screen readers', () => {
    render(
      <Meadow
        group={group([
          person({ key: 'a', item_id: 7, name: 'Ana', mood: 'furious', anger: 0.9, excerpt: 'Where is my inbox?' }),
          person({ key: 'b', item_id: 8, name: 'Bo', mood: 'beaming', source_kind: 'x' }),
        ])}
        history={null}
        productHref="/?range=7d&product=cora"
      />,
    )

    const meadow = screen.getByRole('region', { name: 'Cora' })
    expect(within(meadow).getByRole('button', { name: /Ana is furious about Cora on Slack.*Where is my inbox/ })).toBeInTheDocument()
    expect(within(meadow).getByRole('button', { name: /Bo is beaming about Cora on X/ })).toBeInTheDocument()
    expect(within(meadow).getByText(/1 smiling · 0 meh · 1 grumpy/)).toBeInTheDocument()
    expect(within(meadow).getByRole('link', { name: 'Just Cora' })).toHaveAttribute('href', '/?range=7d&product=cora')
  })

  it('draws a hover card only while a customer is hovered or focused, linking to their item', () => {
    render(<Meadow group={group([person({ key: 'a', item_id: 7, name: 'Ana' })])} history={null} productHref="/?product=cora" />)
    const ana = screen.getByRole('button', { name: /Ana is meh/ })

    expect(screen.queryByRole('link', { name: 'Open in the feed' })).toBeNull()

    fireEvent.focus(ana)
    expect(screen.getByRole('link', { name: 'Open in the feed' })).toHaveAttribute('href', '/items/7')

    fireEvent.blur(ana)
    expect(screen.queryByRole('link', { name: 'Open in the feed' })).toBeNull()

    fireEvent.pointerEnter(ana.closest('li') as HTMLElement)
    expect(screen.getByRole('link', { name: 'Open in the feed' })).toBeInTheDocument()
  })

  it('animates a customer whose mood changed and pops in a newcomer', () => {
    const { container } = render(
      <Meadow
        group={group([person({ key: 'a', mood: 'furious' }), person({ key: 'b', seed: 'zzz', mood: 'content' })])}
        history={new Map([['a', 'content']])}
        productHref="/?product=cora"
      />,
    )

    expect(container.querySelectorAll('.hh-changed')).toHaveLength(1)
    expect(container.querySelectorAll('.hh-splash')).toHaveLength(1)
    expect(container.querySelectorAll('.hh-arrive')).toHaveLength(1)
  })

  it('does not animate anyone on first paint', () => {
    const { container } = render(<Meadow group={group([person({ key: 'a' })])} history={null} productHref="/?product=cora" />)

    expect(container.querySelector('.hh-changed, .hh-arrive')).toBeNull()
  })
})

function openCard(name: string): HTMLElement {
  fireEvent.focus(screen.getByRole('button', { name: new RegExp(`^${name} is `) }))
  return screen.getByRole('link', { name: 'Open in the feed' }).parentElement as HTMLElement
}

function meadow(characters: MoodCharacter[], props: Partial<ComponentProps<typeof Meadow>> = {}) {
  return <Meadow group={group(characters)} history={null} productHref="/?product=cora" {...props} />
}

describe('the status note in an opened card', () => {
  const notes = {
    claimed: 'An agent has claimed this',
    in_progress: 'An agent is working on it',
    handled: 'Handled',
    dismissed: 'Dismissed',
  } as const

  it.each(Object.entries(notes) as [keyof typeof notes, string][])('tells the reader about a %s item', (status, note) => {
    render(meadow([person({ status })]))

    expect(screen.queryByText(note)).toBeNull()
    expect(within(openCard('Ana')).getByText(note)).toBeInTheDocument()
  })

  it('says nothing about a new item', () => {
    render(meadow([person({ status: 'new', excerpt: 'Hello there' })]))

    expect([...openCard('Ana').children].map((child) => child.tagName)).toEqual(['P', 'P', 'BLOCKQUOTE', 'A'])
  })
})

describe('a live reload', () => {
  const ana = person({ key: 'a', seed: 'ana', name: 'Ana', last_message_at: '2026-01-01T00:00:00Z' })
  const bo = person({ key: 'b', seed: 'bo', name: 'Bo', last_message_at: '2026-01-01T00:00:00Z' })

  beforeEach(() => {
    drew.mockClear()
  })

  it('leaves everyone alone when their fresh copies are equal', () => {
    const { rerender } = render(meadow([ana, bo]))
    expect(drew).toHaveBeenCalledTimes(2)
    drew.mockClear()

    rerender(meadow([{ ...ana }, { ...bo }]))

    expect(drew).not.toHaveBeenCalled()
  })

  it('redraws only the person who changed', () => {
    const { rerender } = render(meadow([ana, bo]))
    drew.mockClear()

    rerender(meadow([{ ...ana, mood: 'content' }, { ...bo }]))

    expect(drew.mock.calls).toEqual([['ana']])
    expect(screen.getByRole('button', { name: /^Ana is content/ })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: /^Bo is meh/ })).toBeInTheDocument()
  })

  it.each<[keyof MoodCharacter, Partial<MoodCharacter>, RegExp]>([
    ['name', { name: 'Anabel' }, /Anabel/],
    ['handle', { handle: '@anabel' }, /@anabel/],
    ['threads', { threads: 3 }, /3 threads/],
    ['excerpt', { excerpt: 'Fixed, thanks' }, /Fixed, thanks/],
    ['source_kind', { source_kind: 'discord' }, /Discord/],
    ['status', { status: 'handled' }, /Handled/],
  ])('brings an open card up to date when the %s changes', (_field, change, shown) => {
    const { rerender } = render(meadow([ana]))
    const card = openCard('Ana')
    expect(card).not.toHaveTextContent(shown)

    rerender(meadow([{ ...ana, ...change }]))

    expect(card).toHaveTextContent(shown)
  })

  it.each<[string, Partial<ComponentProps<typeof Meadow>>, string]>([
    ['the product is renamed', { group: { ...group([ana]), product: { slug: 'cora', name: 'Cora 2', retired: false } } }, 'Ana is meh about Cora 2'],
    ['the product is no longer known', { group: { ...group([ana]), product: null } }, 'Ana is meh on Slack'],
  ])('describes an unchanged person anew when %s', (_case, props, description) => {
    const { rerender } = render(meadow([ana]))

    rerender(meadow([ana], props))

    expect(screen.getByRole('button', { name: new RegExp(`^${description}`) })).toBeInTheDocument()
  })

  it('animates an unchanged person once the history says their mood moved', () => {
    const { container, rerender } = render(meadow([ana]))

    rerender(meadow([{ ...ana }], { history: new Map([['a', 'furious']]) }))

    expect(container.querySelectorAll('.hh-changed')).toHaveLength(1)
  })

  it('quotes an unchanged person aloud once someone louder leaves', () => {
    const loud = person({ key: 'l', seed: 'loud', name: 'Lou', mood: 'furious', anger: 0.9, excerpt: 'Broken!' })
    const quieter = { ...ana, mood: 'beaming' as const, excerpt: 'Lovely' }
    const { container, rerender } = render(meadow([loud, quieter]))
    expect(container.querySelector('.hh-bubble')).toHaveTextContent('Broken!')

    rerender(meadow([{ ...quieter }]))

    expect(container.querySelector('.hh-bubble')).toHaveTextContent('Lovely')
  })
})

describe('the hills under a wrapped crowd', () => {
  type Box = { top: number; height: number }
  let layout: Record<string, Box>
  let observers: { target: Element | null; changed: () => void }[]

  const crowd = ['Ana', 'Bo', 'Cy', 'Di'].map((name) => person({ key: name, seed: name, name }))

  function boxOf(element: HTMLElement): Box {
    const name = Object.keys(layout).find((each) => element.tagName === 'LI' && element.textContent?.includes(each))
    return name ? layout[name] : { top: 0, height: 0 }
  }

  function hillTops(container: HTMLElement): string[] {
    return [...container.querySelectorAll<HTMLElement>('.hh-hill')].map((hill) => hill.style.top)
  }

  function under(...bottoms: number[]): string[] {
    return bottoms.map((bottom) => `calc(${bottom}px - var(--hh-hill))`)
  }

  beforeEach(() => {
    layout = {}
    observers = []
    vi.spyOn(HTMLElement.prototype, 'offsetTop', 'get').mockImplementation(function (this: HTMLElement) {
      return boxOf(this).top
    })
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockImplementation(function (this: HTMLElement) {
      return boxOf(this).height
    })
    vi.stubGlobal(
      'ResizeObserver',
      class {
        private entry: (typeof observers)[number]
        constructor(changed: () => void) {
          this.entry = { target: null, changed }
          observers.push(this.entry)
        }
        observe(target: Element) {
          this.entry.target = target
        }
        disconnect() {
          this.entry.target = null
        }
      },
    )
  })

  it('raises one hill under each row', () => {
    layout = { Ana: { top: 0, height: 100 }, Bo: { top: 20, height: 80 }, Cy: { top: 110, height: 100 }, Di: { top: 110, height: 100 } }

    const { container } = render(meadow(crowd))

    expect(hillTops(container)).toEqual(under(100, 210))
  })

  it('keeps people who end within six pixels of each other on one hill, at the lowest foot', () => {
    layout = { Ana: { top: 0, height: 100 }, Bo: { top: 0, height: 106 }, Cy: { top: 0, height: 113 } }

    const { container } = render(meadow(crowd.slice(0, 3)))

    expect(hillTops(container)).toEqual(under(106, 113))
  })

  it('moves the hills when the crowd wraps differently', () => {
    layout = { Ana: { top: 0, height: 100 }, Bo: { top: 0, height: 100 } }
    const { container } = render(meadow(crowd.slice(0, 2)))
    expect(hillTops(container)).toEqual(under(100))

    layout.Bo = { top: 110, height: 100 }
    act(() => observers.filter(({ target }) => target?.tagName === 'UL').forEach(({ changed }) => changed()))

    expect(hillTops(container)).toEqual(under(100, 210))
  })

  it('adds a hill when a newcomer starts a row', () => {
    layout = { Ana: { top: 0, height: 100 }, Bo: { top: 110, height: 100 } }
    const { container, rerender } = render(meadow(crowd.slice(0, 1)))
    expect(hillTops(container)).toEqual(under(100))

    rerender(meadow(crowd.slice(0, 2)))

    expect(hillTops(container)).toEqual(under(100, 210))
  })

  it('stops measuring once it is gone', () => {
    const { unmount } = render(meadow(crowd))
    expect(observers.filter(({ target }) => target)).toHaveLength(1)

    unmount()

    expect(observers.filter(({ target }) => target)).toHaveLength(0)
  })
})

describe('a meadow away from the viewport', () => {
  type Watcher = { target: Element | null; margin: number; report: (entries: { isIntersecting: boolean }[]) => void }
  let watchers: Watcher[]

  // Puts the meadow this many pixels outside the viewport, as the browser would report it.
  function place(distance: number) {
    act(() =>
      watchers.filter(({ target }) => target).forEach(({ margin, report }) => report([{ isIntersecting: distance <= margin }])),
    )
  }

  beforeEach(() => {
    watchers = []
    vi.stubGlobal(
      'IntersectionObserver',
      class {
        private watcher: Watcher
        constructor(report: Watcher['report'], { rootMargin }: { rootMargin: string }) {
          this.watcher = { target: null, margin: parseInt(rootMargin, 10), report }
          watchers.push(this.watcher)
        }
        observe(target: Element) {
          this.watcher.target = target
        }
        disconnect() {
          this.watcher.target = null
        }
      },
    )
  })

  it('pauses just off screen, with its people still painted', () => {
    const { container } = render(meadow([person({})]))
    const section = screen.getByRole('region', { name: 'Cora' })
    expect(section).not.toHaveClass('hh-offscreen')

    place(400)
    expect(section).toHaveClass('hh-offscreen')
    expect(container.querySelector('.hh-unpainted')).toBeNull()

    place(0)
    expect(section).not.toHaveClass('hh-offscreen')
  })

  it('stops painting its people when far away, and paints them again on the way back', () => {
    const { container } = render(meadow([person({})]))
    expect(container.querySelector('.hh-unpainted')).toBeNull()

    place(5000)
    expect(container.querySelectorAll('.hh-unpainted')).toHaveLength(1)
    expect(screen.getByRole('button', { name: /^Ana is meh/ })).toBeInTheDocument()

    place(400)
    expect(container.querySelector('.hh-unpainted')).toBeNull()
  })

  it('waits to paint a meadow that is not eager until it comes near', () => {
    const { container } = render(meadow([person({})], { eager: false }))
    expect(container.querySelectorAll('.hh-unpainted')).toHaveLength(1)

    place(400)

    expect(container.querySelector('.hh-unpainted')).toBeNull()
  })

  it('stops watching the viewport once it is gone', () => {
    const { unmount } = render(meadow([person({})]))
    expect(watchers.filter(({ target }) => target)).toHaveLength(2)

    unmount()

    expect(watchers.filter(({ target }) => target)).toHaveLength(0)
  })
})

describe('the aside', () => {
  it('appears inside its meadow', () => {
    render(meadow([person({})], { aside: <p>Complaints are up</p> }))

    expect(within(screen.getByRole('region', { name: 'Cora' })).getByText('Complaints are up')).toBeInTheDocument()
  })

  it('takes no room when there is none', () => {
    const { container, rerender } = render(meadow([person({})]))
    const section = container.querySelector('section') as HTMLElement
    const without = section.childElementCount

    rerender(meadow([person({})], { aside: <p>Complaints are up</p> }))

    expect(section.childElementCount).toBe(without + 1)
  })
})

describe('the heading of a meadow', () => {
  const quiet = { beaming: 0, content: 0, relieved: 0, meh: 0, grumpy: 0, furious: 0, pending: 0 }

  function header(overrides: Partial<MoodGroup>): HTMLElement {
    const { container } = render(meadow([person({})], { group: { ...group([person({})]), ...overrides } }))
    return container.querySelector('header') as HTMLElement
  }

  it.each<[string, Partial<MoodGroup>, string]>([
    ['leaves out what there is none of', { mood: null, counts: quiet }, '0 smiling · 0 meh · 0 grumpy'],
    [
      'counts every mood',
      { mood: 'content', counts: { beaming: 1, content: 2, relieved: 4, meh: 8, grumpy: 16, furious: 32, pending: 64 } },
      'Content overall · 7 smiling (4 relieved) · 8 meh · 48 grumpy · 64 still reading',
    ],
  ])('%s in its count line', (_case, overrides, line) => {
    expect(header(overrides).querySelector('p')?.textContent).toBe(line)
  })

  it('puts the sky, the title, the count line and the product link in that order', () => {
    expect([...header({}).children].map((child) => child.tagName.toUpperCase())).toEqual(['SVG', 'H2', 'P', 'A'])
  })

  it('marks a retired product', () => {
    expect(header({ product: { slug: 'cora', name: 'Cora', retired: true } }).querySelector('h2')?.textContent).toBe('Cora(retired)')
  })

  it('links nowhere when the product is not known', () => {
    const unknown = header({ product: null })

    expect(screen.getByRole('region', { name: 'Not sure which product' })).toContainElement(unknown)
    expect(unknown.querySelector('a')).toBeNull()
  })
})

describe('an opened card', () => {
  it('leaves out the handle, the threads and the quote when there are none', () => {
    render(meadow([person({ handle: null, threads: 1, excerpt: '' })]))

    expect([...openCard('Ana').children].map((child) => child.textContent)).toEqual([
      'Anais shrugging',
      'Slack · just now',
      'Open in the feed',
    ])
  })

  it('tells who it is, where they wrote, what they said and what is being done', () => {
    render(meadow([person({ threads: 2, status: 'claimed' })]))

    expect([...openCard('Ana').children].map((child) => child.textContent)).toEqual([
      'Anais shrugging',
      '@ana · Slack · just now · 2 threads',
      '“Hello there”',
      'An agent has claimed this',
      'Open in the feed',
    ])
  })
})

describe('a person', () => {
  it('is painted on a new element when their mood changes, and otherwise keeps theirs', () => {
    const { container, rerender } = render(meadow([person({})]))
    const portrait = () => screen.getByRole('button', { name: /^Ana/ }).firstElementChild
    const first = portrait()

    rerender(meadow([person({ name: 'Anabel' })]))
    expect(portrait()).toBe(first)

    rerender(meadow([person({ name: 'Anabel', mood: 'content' })]))
    expect(portrait()).not.toBe(first)
    expect(container.querySelectorAll('button')).toHaveLength(1)
  })
})

describe('the bubble of the loudest person', () => {
  function edges(left: number, right: number): DOMRect {
    return { left, right } as DOMRect
  }

  const loud = person({ key: 'l', seed: 'loud', name: 'Lou', mood: 'furious', anger: 0.9, excerpt: 'Broken!' })
  let bubble: DOMRect

  beforeEach(() => {
    vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      return this.matches('.hh-bubble') ? bubble : edges(0, 300)
    })
  })

  function nudge(): string | undefined {
    return document.querySelector<HTMLElement>('.hh-bubble')?.style.getPropertyValue('--hh-nudge')
  }

  it.each([
    ['past the left edge', edges(-12, 100), '20px'],
    ['past the right edge', edges(200, 320), '-28px'],
    ['inside', edges(50, 150), '0px'],
  ])('stays in its meadow when it starts %s', (_case, start, moved) => {
    bubble = start
    render(meadow([loud]))

    expect(nudge()).toBe(moved)
  })

  it('moves as the window resizes, for whoever is loudest by then', () => {
    bubble = edges(50, 150)
    const cheerful = person({ key: 'c', seed: 'cheer', name: 'Cher', mood: 'beaming', excerpt: 'Lovely' })
    const { rerender } = render(meadow([loud, cheerful]))
    rerender(meadow([cheerful]))

    bubble = edges(-12, 100)
    fireEvent(window, new Event('resize'))

    expect(nudge()).toBe('20px')
  })

  it('stops following the window when they are no longer the loudest', () => {
    bubble = edges(50, 150)
    const { rerender } = render(meadow([loud]))
    const listeners = vi.spyOn(window, 'removeEventListener')

    rerender(meadow([{ ...loud, mood: 'meh' }]))

    expect(nudge()).toBeUndefined()
    expect(listeners.mock.calls.filter(([type]) => type === 'resize')).toHaveLength(1)
  })
})
