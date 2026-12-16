// Busca subtítulos en español e inglés para lo que se está reproduciendo.
// Equivalente a App/Sources/Player/SubtitleSearchView.swift.
import { useEffect, useState } from 'react'
import { ArrowDownCircle, Check, CircleHelp, Trash2, TriangleAlert } from 'lucide-react'
import type { LibraryFile, LibraryItem } from '../core/models'
import { LANGUAGE_NAME, SUBTITLE_LANGUAGES, subtitleDisplayName, subtitleLanguage, type SubtitleResult } from '../core/subtitles'
import { deleteSubtitle, downloadSubtitle, search, select, useSubtitles, type SavedSubtitle } from '../store/subtitles'
import { Row, Section, Sheet, Spinner } from '../components/ui'

const EMPTY: SavedSubtitle[] = []

export function SubtitleSearchSheet({
  item,
  file,
  onPick,
  onClose,
}: {
  item: LibraryItem
  file: LibraryFile
  onPick: (sub: SavedSubtitle) => void
  onClose: () => void
}) {
  const saved = useSubtitles((s) => s.saved[file.id] ?? EMPTY)
  const selected = useSubtitles((s) => s.selected[file.id])
  const [results, setResults] = useState<SubtitleResult[]>([])
  const [loading, setLoading] = useState(!!item.meta)
  const [error, setError] = useState<string | null>(null)
  const [downloading, setDownloading] = useState<string | null>(null)

  useEffect(() => {
    if (!item.meta) return
    let cancelled = false
    search(item, file)
      .then((r) => !cancelled && setResults(r))
      .catch((e: unknown) => !cancelled && setError(`No se pudo buscar: ${e instanceof Error ? e.message : String(e)}`))
      .finally(() => !cancelled && setLoading(false))
    return () => {
      cancelled = true
    }
  }, [item, file])

  async function pick(r: SubtitleResult) {
    setDownloading(r.id)
    try {
      onPick(await downloadSubtitle(r, file.id))
    } catch (e) {
      setError(`No se pudo descargar el subtítulo: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setDownloading(null)
    }
  }

  return (
    <Sheet title="Subtítulos" onClose={onClose} tall>
      <div className="py-2">
        {saved.length ? (
          <Section title="Descargados">
            {saved.map((sub) => {
              const lang = subtitleLanguage(sub.lang)
              return (
                <Row
                  key={sub.id}
                  onClick={() => {
                    select(sub.id, file.id)
                    onPick(sub)
                  }}
                  trailing={
                    <span className="flex items-center gap-3">
                      {selected === sub.id ? <Check className="size-5 text-accent" /> : null}
                      <button
                        onClick={(e) => {
                          e.stopPropagation()
                          void deleteSubtitle(sub, file.id)
                        }}
                        aria-label="Borrar"
                        className="p-1 text-red-400"
                      >
                        <Trash2 className="size-5" />
                      </button>
                    </span>
                  }
                >
                  <span className="line-clamp-2 text-[15px]">{sub.name}</span>
                  {lang ? <span className="text-xs text-zinc-400">{LANGUAGE_NAME[lang]}</span> : null}
                </Row>
              )
            })}
          </Section>
        ) : null}

        {!item.meta ? (
          <Message icon={<CircleHelp className="size-5" />}>
            Identifica primero el título (Editar identificación) para poder buscar subtítulos.
          </Message>
        ) : loading ? (
          <Message icon={<Spinner />}>Buscando…</Message>
        ) : error ? (
          <Message icon={<TriangleAlert className="size-5" />}>{error}</Message>
        ) : results.length === 0 ? (
          <p className="px-8 py-6 text-zinc-400">No hay subtítulos en español ni en inglés para este título.</p>
        ) : (
          SUBTITLE_LANGUAGES.map((language) => {
            const list = results.filter((r) => subtitleLanguage(r.lang) === language)
            if (!list.length) return null
            return (
              <Section key={language} title={`${LANGUAGE_NAME[language]} (${list.length})`}>
                {list.map((r) => (
                  <Row
                    key={r.id}
                    onClick={downloading ? undefined : () => void pick(r)}
                    trailing={
                      downloading === r.id ? (
                        <Spinner />
                      ) : saved.some((s) => s.id === r.id) ? (
                        <ArrowDownCircle className="size-5 text-accent" />
                      ) : null
                    }
                  >
                    <span className="line-clamp-2 text-[15px] break-all">{subtitleDisplayName(r)}</span>
                  </Row>
                ))}
              </Section>
            )
          })
        )}
      </div>
    </Sheet>
  )
}

function Message({ icon, children }: { icon: React.ReactNode; children: React.ReactNode }) {
  return (
    <div className="mx-4 my-2 flex items-center gap-3 rounded-xl bg-zinc-800 px-4 py-3 text-orange-300">
      {icon}
      <span>{children}</span>
    </div>
  )
}
