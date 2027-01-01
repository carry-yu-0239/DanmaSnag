package io.danmasnag.danmasnag
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Android Keystore AES-GCM, private no-backup storage; no plaintext fallback.
class SecureSessionStore(context: Context,private val alias:String="DanmaSnag.Session.v2",fileName:String="danmasnag-session.v2"){
    private val file=AtomicFile(File(context.noBackupFilesDir,fileName))
    private fun key(create:Boolean):SecretKey{
        val ks=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
        val old=ks.getKey(alias,null)
        if(old is SecretKey)return old
        require(create){"未找到登录态密钥"}
        val generator=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).setRandomizedEncryptionRequired(true).build())
        return generator.generateKey()
    }
    @Synchronized fun read():Map<String,Any?>{
        val raw=try{file.readFully()}catch(e:java.io.FileNotFoundException){return mapOf("state" to "missing")}
        if(raw.isEmpty())return mapOf("state" to "empty") // Logout tombstone prevents old-cookie migration.
        require(raw.size>=30 && raw[0].toInt()==1){"登录态格式损坏"}
        val len=raw[1].toInt() and 255
        require(len in 12..16 && raw.size>2+len+16){"登录态格式损坏"}
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key(false),GCMParameterSpec(128,raw.copyOfRange(2,2+len)))
        val plain=cipher.doFinal(raw.copyOfRange(2+len,raw.size)).toString(Charsets.UTF_8)
        return mapOf("state" to "ok","data" to plain)
    }
    @Synchronized fun write(value:String){
        val bytes=value.toByteArray(Charsets.UTF_8)
        require(bytes.isNotEmpty()&&bytes.size<=131072){"登录态尺寸不合法"}
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,key(true))
        val iv=cipher.iv
        save(byteArrayOf(1,iv.size.toByte())+iv+cipher.doFinal(bytes))
        require(read()["data"]==value){"登录态写入验证失败"}
    }
    @Synchronized fun delete(){save(byteArrayOf())}
    private fun save(bytes:ByteArray){
        val out=file.startWrite()
        try{out.write(bytes);file.finishWrite(out)}catch(e:Exception){file.failWrite(out);throw e}
    }
}
