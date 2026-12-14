package com.davplayer.app.data

/** Cinemeta devuelve los géneros en inglés; los mostramos en castellano. */
object Genres {
    private val spanish = mapOf(
        "Action" to "Acción", "Adventure" to "Aventura", "Animation" to "Animación", "Biography" to "Biografía",
        "Comedy" to "Comedia", "Crime" to "Crimen", "Documentary" to "Documental", "Drama" to "Drama",
        "Family" to "Familia", "Fantasy" to "Fantasía", "Film-Noir" to "Cine negro", "History" to "Historia",
        "Horror" to "Terror", "Music" to "Música", "Musical" to "Musical", "Mystery" to "Misterio",
        "News" to "Noticias", "Reality-TV" to "Reality", "Romance" to "Romance", "Sci-Fi" to "Ciencia ficción",
        "Science Fiction" to "Ciencia ficción", "Sport" to "Deporte", "Talk-Show" to "Entrevistas",
        "Game-Show" to "Concursos", "Thriller" to "Suspense", "War" to "Bélica", "Western" to "Western",
    )

    fun displayName(genre: String): String = spanish[genre] ?: genre
}
