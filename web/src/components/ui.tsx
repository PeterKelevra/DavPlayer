import { useEffect, useState, type ReactNode } from 'react'
import { useNavigate } from 'react-router'
import { ChevronLeft, Loader2, Star, X } from 'lucide-react'
import { create } from 'zustand'

export function cn(...classes: (string | false | null | undefined)[]) {
  return classes.filter(Boolean).join(' ')
}

export function Spinner({ className }: { className?: string }) {
  return <Loader2 className={cn('size-5 animate-spin text-zinc-400', className)} aria-hidden />
}

/**
 * Imagen con reintentos (hasta 3, con espera creciente), como ImageLoader.swift: si fallan muchas
 * carátulas a la vez tras un escaneo no se quedan en blanco. El service worker las guarda en caché.
 */
export function Img({ src, alt = '', className, fallback }: { src?: string; alt?: string; className?: string; fallback?: ReactNode }) {
  const [attempt, setAttempt] = useState(0)
  const [failed, setFailed] = useState(false)
  const [loadedSrc, setLoadedSrc] = useState<string | undefined>()
  useEffect(() => {
    setAttempt(0)
    setFailed(false)
  }, [src])
  if (!src || failed) return <>{fallback ?? null}</>
  return (
    <>
      {loadedSrc !== src ? fallback : null}
      <img
        key={`${src}#${attempt}`}
        src={src}
        alt={alt}
        loading="lazy"
        decoding="async"
        draggable={false}
        className={cn(className, loadedSrc !== src && 'absolute opacity-0')}
        onLoad={() => setLoadedSrc(src)}
        onError={() => {
          if (attempt >= 2) setFailed(true)
          else setTimeout(() => setAttempt((a) => a + 1), 1500 * (attempt + 1))
        }}
      />
    </>
  )
}

/** "★ 7,8" con color según la nota. */
export function RatingBadge({ value, large }: { value: number; large?: boolean }) {
  const color = value >= 7.5 ? 'text-green-400' : value >= 6 ? 'text-yellow-400' : 'text-zinc-400'
  return (
    <span className={cn('inline-flex shrink-0 items-center gap-0.5 font-semibold', color, large ? 'text-base' : 'text-[10px]')}>
      <Star className={cn('fill-current', large ? 'size-3.5' : 'size-2.5')} aria-hidden />
      {value.toLocaleString('es-ES', { minimumFractionDigits: 1, maximumFractionDigits: 1 })}
    </span>
  )
}

/** Cabecera de las pantallas principales: título grande a la izquierda y los iconos a su derecha. */
export function ScreenHeader({ title, back, children }: { title: string; back?: boolean; children?: ReactNode }) {
  const navigate = useNavigate()
  return (
    <header className="pt-safe sticky top-0 z-20 bg-black/85 backdrop-blur-xl">
      <div className="flex h-13 items-center gap-2 px-4">
        {back ? (
          <button onClick={() => navigate(-1)} className="-ml-2 flex size-10 items-center justify-center text-accent" aria-label="Atrás">
            <ChevronLeft className="size-7" />
          </button>
        ) : null}
        <h1 className={cn('min-w-0 flex-1 truncate font-bold', back ? 'text-lg' : 'text-[28px]')}>{title}</h1>
        <div className="flex items-center gap-1 text-accent">{children}</div>
      </div>
    </header>
  )
}

export function IconButton({
  label,
  onClick,
  children,
  disabled,
  className,
}: {
  label: string
  onClick?: () => void
  children: ReactNode
  disabled?: boolean
  className?: string
}) {
  return (
    <button
      onClick={onClick}
      disabled={disabled}
      aria-label={label}
      title={label}
      className={cn('flex size-10 items-center justify-center rounded-full active:bg-white/10 disabled:opacity-40', className)}
    >
      {children}
    </button>
  )
}

export function Button({
  children,
  onClick,
  variant = 'secondary',
  disabled,
  loading,
  className,
  type = 'button',
}: {
  children: ReactNode
  onClick?: () => void
  variant?: 'primary' | 'secondary' | 'danger' | 'plain'
  disabled?: boolean
  loading?: boolean
  className?: string
  type?: 'button' | 'submit'
}) {
  const styles = {
    primary: 'bg-accent text-white font-semibold active:brightness-90',
    secondary: 'bg-white/10 text-accent active:bg-white/15',
    danger: 'bg-red-500/15 text-red-400 active:bg-red-500/25',
    plain: 'text-accent active:opacity-60',
  }[variant]
  return (
    <button
      type={type}
      onClick={onClick}
      disabled={disabled || loading}
      className={cn('inline-flex min-h-11 items-center justify-center gap-2 rounded-xl px-4 text-[15px] disabled:opacity-40', styles, className)}
    >
      {loading ? <Spinner className="size-4 text-current" /> : null}
      {children}
    </button>
  )
}

/** Panel que sube desde abajo (como las hojas de iOS), con título y botón de cerrar. */
export function Sheet({
  title,
  onClose,
  children,
  actions,
  tall,
}: {
  title: string
  onClose: () => void
  children: ReactNode
  /** Botones a la derecha del título (p. ej. Guardar). Si no hay, se muestra "Cerrar". */
  actions?: ReactNode
  tall?: boolean
}) {
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === 'Escape' && onClose()
    addEventListener('keydown', onKey)
    return () => removeEventListener('keydown', onKey)
  }, [onClose])
  return (
    <div className="to-screen-bottom fixed inset-0 z-[60] flex items-end justify-center" role="dialog" aria-modal aria-label={title}>
      <div className="absolute inset-0 bg-black/60" onClick={onClose} />
      <div
        className={cn(
          'animate-sheet pb-safe relative flex w-full max-w-xl flex-col rounded-t-2xl bg-zinc-900 text-zinc-100 shadow-2xl',
          tall ? 'h-[92dvh]' : 'max-h-[85dvh]',
        )}
      >
        <div className="flex h-13 shrink-0 items-center gap-2 border-b border-white/10 px-4">
          <h2 className="min-w-0 flex-1 truncate text-[17px] font-semibold">{title}</h2>
          {actions ?? (
            <button onClick={onClose} className="text-accent active:opacity-60" aria-label="Cerrar">
              <X className="size-6" />
            </button>
          )}
        </div>
        <div className="min-h-0 flex-1 overflow-y-auto overscroll-contain">{children}</div>
      </div>
    </div>
  )
}

/** Grupo de filas con fondo, como las secciones de una lista agrupada de iOS. */
export function Section({ title, footer, children }: { title?: ReactNode; footer?: ReactNode; children: ReactNode }) {
  return (
    <section className="px-4 py-2">
      {title ? <h3 className="px-3 pb-1.5 text-[13px] text-zinc-400 uppercase">{title}</h3> : null}
      <div className="divide-y divide-white/10 overflow-hidden rounded-xl bg-zinc-900">{children}</div>
      {footer ? <p className="px-3 pt-1.5 text-[13px] text-zinc-500">{footer}</p> : null}
    </section>
  )
}

export function Row({
  children,
  onClick,
  trailing,
  className,
}: {
  children: ReactNode
  onClick?: () => void
  trailing?: ReactNode
  className?: string
}) {
  // div con role=button (no <button>) para que la fila pueda llevar botones dentro
  return (
    <div
      onClick={onClick}
      role={onClick ? 'button' : undefined}
      tabIndex={onClick ? 0 : undefined}
      onKeyDown={onClick ? (e) => (e.key === 'Enter' || e.key === ' ') && (e.preventDefault(), onClick()) : undefined}
      className={cn(
        'flex min-h-11 w-full items-center gap-3 px-4 py-2.5 text-left text-[16px]',
        onClick && 'cursor-pointer active:bg-white/10',
        className,
      )}
    >
      <div className="min-w-0 flex-1">{children}</div>
      {trailing}
    </div>
  )
}

export function LabeledValue({ label, value }: { label: string; value: ReactNode }) {
  return (
    <Row trailing={<span className="text-zinc-400">{value}</span>}>
      <span>{label}</span>
    </Row>
  )
}

export function Empty({ icon, title, children }: { icon: ReactNode; title: string; children?: ReactNode }) {
  return (
    <div className="flex flex-col items-center px-8 py-16 text-center">
      <div className="mb-3 text-zinc-500 [&>svg]:size-12">{icon}</div>
      <p className="text-xl font-bold">{title}</p>
      {children ? <div className="mt-2 text-[15px] text-zinc-400">{children}</div> : null}
    </div>
  )
}

export function ProgressBar({ value, className, color = 'bg-accent' }: { value: number; className?: string; color?: string }) {
  return (
    <div className={cn('h-1 overflow-hidden rounded-full bg-white/25', className)}>
      <div className={cn('h-full rounded-full', color)} style={{ width: `${Math.max(0, Math.min(1, value)) * 100}%` }} />
    </div>
  )
}

/** Progreso circular pequeño (botón de descarga en curso). */
export function Ring({ value, size = 26, children }: { value: number; size?: number; children?: ReactNode }) {
  const r = size / 2 - 2
  const c = 2 * Math.PI * r
  return (
    <span className="relative inline-flex items-center justify-center" style={{ width: size, height: size }}>
      <svg width={size} height={size} className="absolute -rotate-90">
        <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke="currentColor" strokeOpacity={0.25} strokeWidth={2.5} />
        <circle cx={size / 2} cy={size / 2} r={r} fill="none" stroke="currentColor" strokeWidth={2.5} strokeDasharray={c} strokeDashoffset={c * (1 - value)} />
      </svg>
      {children}
    </span>
  )
}

// MARK: - Avisos (toasts)

interface Toast {
  id: number
  text: string
  tone: 'error' | 'info'
}

export const useToasts = create<{ list: Toast[] }>()(() => ({ list: [] }))

export function toast(text: string, tone: Toast['tone'] = 'info') {
  const id = Date.now() + Math.random()
  useToasts.setState((s) => ({ list: [...s.list, { id, text, tone }] }))
  setTimeout(() => useToasts.setState((s) => ({ list: s.list.filter((t) => t.id !== id) })), 4000)
}

export function Toasts() {
  const list = useToasts((s) => s.list)
  return (
    <div className="toast-bottom pointer-events-none fixed inset-x-0 z-[80] flex flex-col items-center gap-2 px-4">
      {list.map((t) => (
        <div
          key={t.id}
          className={cn(
            'max-w-md rounded-2xl px-4 py-2.5 text-sm shadow-xl backdrop-blur',
            t.tone === 'error' ? 'bg-red-600/90 text-white' : 'bg-zinc-800/95 text-zinc-100',
          )}
        >
          {t.text}
        </div>
      ))}
    </div>
  )
}

/** Estado de conexión del navegador (para el modo sin conexión). */
export function useOnline(): boolean {
  const [online, setOnline] = useState(navigator.onLine)
  useEffect(() => {
    const on = () => setOnline(true)
    const off = () => setOnline(false)
    addEventListener('online', on)
    addEventListener('offline', off)
    return () => {
      removeEventListener('online', on)
      removeEventListener('offline', off)
    }
  }, [])
  return online
}
