package com.davplayer.app.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import kotlinx.serialization.encodeToString
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.Json
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Ficheros JSON en el almacenamiento privado de la app (files/DavPlayer). */
object Storage {
    lateinit var context: Context
        private set
    lateinit var dir: File
        private set

    /** Un solo hilo para escribir ficheros (evita escrituras simultáneas del mismo JSON). */
    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    val io = kotlinx.coroutines.Dispatchers.IO.limitedParallelism(1)

    val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false }

    fun init(context: Context) {
        this.context = context.applicationContext
        dir = File(context.filesDir, "DavPlayer").apply { mkdirs() }
    }

    inline fun <reified T> load(name: String): T? = runCatching {
        val f = File(dir, name)
        if (f.exists()) json.decodeFromString<T>(f.readText()) else null
    }.onFailure { Log.w("DavPlayer", "No se pudo leer $name", it) }.getOrNull()

    inline fun <reified T> save(value: T, name: String) {
        runCatching {
            val tmp = File(dir, "$name.tmp")
            tmp.writeText(json.encodeToString(value))
            tmp.renameTo(File(dir, name))
        }.onFailure { Log.w("DavPlayer", "No se pudo guardar $name", it) }
    }
}

/**
 * Contraseñas de los servidores, cifradas con una clave AES del Android Keystore
 * (la clave nunca sale del hardware seguro del teléfono).
 */
object Credentials {
    private const val ALIAS = "davplayer_credentials"
    private val prefs by lazy { Storage.context.getSharedPreferences("credenciales", Context.MODE_PRIVATE) }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    fun set(password: String, account: String): Boolean = runCatching {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val enc = cipher.iv + cipher.doFinal(password.toByteArray())
        prefs.edit().putString(account, Base64.encodeToString(enc, Base64.NO_WRAP)).commit()
    }.getOrDefault(false)

    fun get(account: String): String? = runCatching {
        val enc = Base64.decode(prefs.getString(account, null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, enc, 0, 12))
        String(cipher.doFinal(enc, 12, enc.size - 12))
    }.getOrNull()

    fun delete(account: String) {
        prefs.edit().remove(account).apply()
    }
}
