import { useCallback } from 'react'
import { useNavigate } from 'react-router'
import { primeAudio } from './libmedia'

export const playPath = (fileId: string) => `/play/${encodeURIComponent(fileId)}`

/**
 * Abre el reproductor. Se llama desde un toque: ahí mismo se activa el audio (iOS lo exige),
 * así el vídeo empieza solo, sin tener que pulsar Play otra vez dentro del reproductor.
 */
export function usePlay() {
  const navigate = useNavigate()
  return useCallback(
    (fileId: string) => {
      primeAudio()
      navigate(playPath(fileId))
    },
    [navigate],
  )
}
