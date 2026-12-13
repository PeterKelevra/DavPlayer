import Foundation

/// Cinemeta devuelve los géneros en inglés; los mostramos en castellano.
enum Genres {
    private static let spanish: [String: String] = [
        "Action": "Acción", "Adventure": "Aventura", "Animation": "Animación", "Biography": "Biografía",
        "Comedy": "Comedia", "Crime": "Crimen", "Documentary": "Documental", "Drama": "Drama",
        "Family": "Familia", "Fantasy": "Fantasía", "Film-Noir": "Cine negro", "History": "Historia",
        "Horror": "Terror", "Music": "Música", "Musical": "Musical", "Mystery": "Misterio",
        "News": "Noticias", "Reality-TV": "Reality", "Romance": "Romance", "Sci-Fi": "Ciencia ficción",
        "Science Fiction": "Ciencia ficción", "Sport": "Deporte", "Talk-Show": "Entrevistas",
        "Game-Show": "Concursos", "Thriller": "Suspense", "War": "Bélica", "Western": "Western",
    ]

    static func displayName(_ genre: String) -> String { spanish[genre] ?? genre }
}
