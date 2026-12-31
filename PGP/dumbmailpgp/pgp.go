// Package dumbmailpgp is Dumbmail's narrow door to OpenPGP: GopenPGP (Proton, MIT) behind a few
// functions gomobile can bind (strings, bytes, bools, plain structs). PGP/MIME's message
// structure, key storage, and everything else live in the app (Swift); this only does the
// cryptography.
//
// Keys go in and out armored. Lists of keys are JSON arrays of armored keys.
package dumbmailpgp

import (
	"bytes"
	gocrypto "crypto"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	"github.com/ProtonMail/gopenpgp/v2/constants"
	"github.com/ProtonMail/gopenpgp/v2/crypto"
	"github.com/ProtonMail/gopenpgp/v2/helper"
)

// GenerateKey makes a new key for "name <email>": Ed25519 to sign, and two subkeys to encrypt,
// X25519 (which every OpenPGP app reads) and ML-KEM-768+X25519 (post-quantum, draft-ietf-openpgp-pqc;
// apps that don't know it skip it and use the other). It's returned armored and not
// passphrase-locked: the app keeps it in the Keychain.
func GenerateKey(name, email string) (string, error) {
	config := keyConfig(packet.PubKeyAlgoEdDSA)
	entity, err := openpgp.NewEntity(name, "", email, config)
	if err != nil {
		return "", err
	}
	if err := entity.AddEncryptionSubkey(keyConfig(packet.PubKeyAlgoMlkem768X25519)); err != nil {
		return "", err
	}
	key, err := crypto.NewKeyFromEntity(entity)
	if err != nil {
		return "", err
	}
	return key.Armor()
}

// AddQuantumSubkey gives an unlocked private key a post-quantum (ML-KEM-768+X25519) subkey to
// encrypt to, keeping everything else (so its fingerprint too). A key that has one is returned
// as it is.
func AddQuantumSubkey(privateArmored string) (string, error) {
	key, err := crypto.NewKeyFromArmored(privateArmored)
	if err != nil {
		return "", err
	}
	if !key.IsPrivate() {
		return "", errors.New("that isn't a private key")
	}
	if locked, err := key.IsLocked(); err != nil || locked {
		return "", errors.New("that key is locked")
	}
	if quantumSafe(key) {
		return privateArmored, nil
	}
	if err := key.GetEntity().AddEncryptionSubkey(keyConfig(packet.PubKeyAlgoMlkem768X25519)); err != nil {
		return "", err
	}
	return key.Armor()
}

// keyConfig is what gopenpgp's GenerateKey(…, "x25519", 0) uses, for the given algorithm, plus
// AEAD: the key says it reads SEIPD v2 (RFC 9580, AES-256 with OCB first), so apps that can
// send it to the key do.
func keyConfig(algorithm packet.PublicKeyAlgorithm) *packet.Config {
	return &packet.Config{
		Algorithm:              algorithm,
		Curve:                  packet.Curve25519,
		DefaultHash:            gocrypto.SHA256,
		DefaultCipher:          packet.CipherAES256,
		DefaultCompressionAlgo: packet.CompressionZLIB,
		AEADConfig:             &packet.AEADConfig{DefaultMode: packet.AEADModeOCB},
	}
}

// quantumSafe: whether mail encrypted to the key now goes to a post-quantum subkey (the one
// go-crypto picks: the newest usable, a post-quantum one winning a tie).
func quantumSafe(key *crypto.Key) bool {
	chosen, ok := key.GetEntity().EncryptionKey(time.Now())
	if !ok {
		return false
	}
	switch chosen.PublicKey.PubKeyAlgo {
	case packet.PubKeyAlgoMlkem768X25519, packet.PubKeyAlgoMlkem1024X448:
		return true
	}
	return false
}

// PublicKey is a key's public half, armored.
func PublicKey(armored string) (string, error) {
	key, err := crypto.NewKeyFromArmored(armored)
	if err != nil {
		return "", err
	}
	return key.GetArmoredPublicKey()
}

// PublicKeyBinary is a key's public half, unarmored (for an Autocrypt header).
func PublicKeyBinary(armored string) ([]byte, error) {
	key, err := crypto.NewKeyFromArmored(armored)
	if err != nil {
		return nil, err
	}
	return key.GetPublicKey()
}

// ArmorBinaryKey armors a key given as bytes (from an Autocrypt header, or a .gpg file).
func ArmorBinaryKey(binary []byte) (string, error) {
	key, err := crypto.NewKey(binary)
	if err != nil {
		return "", err
	}
	return key.Armor()
}

// KeyInfo describes a key.
type KeyInfo struct {
	Fingerprint string
	KeyID       string
	// The addresses in its user IDs, one per line, lowercased.
	Emails     string
	Name       string
	IsPrivate  bool
	IsLocked   bool
	CanEncrypt bool
	IsExpired  bool
	IsRevoked  bool
	// Mail encrypted to it is post-quantum (ML-KEM), not only X25519 or RSA.
	QuantumSafe bool
	// Unix seconds.
	Created int64
}

// Info describes an armored key.
func Info(armored string) (*KeyInfo, error) {
	key, err := crypto.NewKeyFromArmored(armored)
	if err != nil {
		return nil, err
	}
	info := &KeyInfo{
		Fingerprint: strings.ToUpper(key.GetFingerprint()),
		KeyID:       strings.ToUpper(key.GetHexKeyID()),
		IsPrivate:   key.IsPrivate(),
		CanEncrypt:  key.CanEncrypt(),
		IsExpired:   key.IsExpired(),
		IsRevoked:   key.IsRevoked(),
		QuantumSafe: quantumSafe(key),
	}
	if info.IsPrivate {
		locked, err := key.IsLocked()
		info.IsLocked = err == nil && locked
	}
	entity := key.GetEntity()
	info.Created = entity.PrimaryKey.CreationTime.Unix()
	var emails []string
	for _, identity := range entity.Identities {
		if identity.UserId == nil {
			continue
		}
		if identity.UserId.Email != "" {
			emails = append(emails, strings.ToLower(identity.UserId.Email))
		}
		if info.Name == "" {
			info.Name = identity.UserId.Name
		}
	}
	info.Emails = strings.Join(emails, "\n")
	return info, nil
}

// Unlock removes a key's passphrase (on import), so the app can keep it in the Keychain.
func Unlock(armored, passphrase string) (string, error) {
	key, err := crypto.NewKeyFromArmored(armored)
	if err != nil {
		return "", err
	}
	locked, err := key.IsLocked()
	if err != nil {
		return "", err
	}
	if !locked {
		return armored, nil
	}
	unlocked, err := key.Unlock([]byte(passphrase))
	if err != nil {
		return "", err
	}
	return unlocked.Armor()
}

// keyRing from a JSON array of armored keys (unusable ones skipped).
func keyRing(keysJSON string) (*crypto.KeyRing, error) {
	var armored []string
	if err := json.Unmarshal([]byte(keysJSON), &armored); err != nil {
		return nil, err
	}
	ring, err := crypto.NewKeyRing(nil)
	if err != nil {
		return nil, err
	}
	for _, text := range armored {
		key, err := crypto.NewKeyFromArmored(text)
		if err != nil {
			continue
		}
		_ = ring.AddKey(key)
	}
	if ring.CountEntities() == 0 {
		return nil, errors.New("no usable keys")
	}
	return ring, nil
}

// Signature is a detached signature and the hash it used (for PGP/MIME's micalg).
type Signature struct {
	Armored string
	// "pgp-sha256", "pgp-sha512", ...
	Micalg string
}

// SignDetached signs data (the exact bytes of a MIME part) with a private key.
func SignDetached(privateArmored string, data []byte) (*Signature, error) {
	ring, err := keyRing(`["` + jsonEscape(privateArmored) + `"]`)
	if err != nil {
		return nil, err
	}
	signature, err := ring.SignDetached(crypto.NewPlainMessage(data))
	if err != nil {
		return nil, err
	}
	armored, err := signature.GetArmored()
	if err != nil {
		return nil, err
	}
	return &Signature{Armored: armored, Micalg: micalg(signature.GetBinary())}, nil
}

// micalg names a signature's hash as PGP/MIME does.
func micalg(binary []byte) string {
	p, err := packet.Read(bytes.NewReader(binary))
	if err != nil {
		return "pgp-sha256"
	}
	if sig, ok := p.(*packet.Signature); ok {
		return "pgp-" + strings.ToLower(strings.ReplaceAll(sig.Hash.String(), "-", ""))
	}
	return "pgp-sha256"
}

// Verification is what checking a signature found.
type Verification struct {
	// Signed, the signature intact, by one of the keys given.
	Valid bool
	// Signed at all (false: no signature, or none that could be read).
	Signed bool
	// Why not, when not Valid.
	Problem string
}

func verification(err error) *Verification {
	if err == nil {
		return &Verification{Valid: true, Signed: true}
	}
	var sigErr crypto.SignatureVerificationError
	if errors.As(err, &sigErr) {
		switch sigErr.Status {
		case constants.SIGNATURE_NOT_SIGNED:
			return &Verification{Signed: false, Problem: "not signed"}
		case constants.SIGNATURE_NO_VERIFIER:
			return &Verification{Signed: true, Problem: "signed with a key that isn't known here"}
		default:
			return &Verification{Signed: true, Problem: "the message was changed after it was signed"}
		}
	}
	return &Verification{Signed: true, Problem: err.Error()}
}

// VerifyDetached checks a detached signature over data against public keys (JSON array).
func VerifyDetached(publicKeysJSON string, data []byte, armoredSignature string) *Verification {
	ring, err := keyRing(publicKeysJSON)
	if err != nil {
		return &Verification{Signed: true, Problem: "signed with a key that isn't known here"}
	}
	signature, err := crypto.NewPGPSignatureFromArmored(armoredSignature)
	if err != nil {
		return &Verification{Signed: false, Problem: "the signature is unreadable"}
	}
	// A signature by a key not given fails like a changed message: tell them apart.
	if issuers, ok := signature.GetSignatureKeyIDs(); ok && !knows(ring, issuers) {
		return &Verification{Signed: true, Problem: "signed with a key that isn't known here"}
	}
	return verification(ring.VerifyDetached(crypto.NewPlainMessage(data), signature, crypto.GetUnixTime()))
}

// Encrypt encrypts data to public keys (JSON array), signing it too if a private key is given.
// The result is an armored PGP MESSAGE.
//
// AEAD (SEIPD v2, RFC 9580) when every recipient's key says it reads it, with the cipher and
// mode they all prefer (AES-256 with OCB for keys made here); otherwise SEIPD v1 with its MDC,
// which every OpenPGP app reads (GnuPG reads only that). go-crypto makes the choice; GopenPGP's
// own Encrypt can't ask for AEAD, so this calls go-crypto directly, as GopenPGP would: a binary
// literal packet, no compression, AES-256 when every key lists it.
func Encrypt(recipientsJSON string, signerArmored string, data []byte) (string, error) {
	recipients, err := keyRing(recipientsJSON)
	if err != nil {
		return "", err
	}
	var to []*openpgp.Entity
	for _, key := range recipients.GetKeys() {
		to = append(to, key.GetEntity())
	}
	var signer *openpgp.Entity
	if signerArmored != "" {
		ring, err := keyRing(`["` + jsonEscape(signerArmored) + `"]`)
		if err != nil {
			return "", err
		}
		signer = ring.GetKeys()[0].GetEntity()
	}
	config := &packet.Config{
		DefaultCipher: packet.CipherAES256,
		AEADConfig:    &packet.AEADConfig{DefaultMode: packet.AEADModeOCB},
	}
	var out bytes.Buffer
	writer, err := openpgp.Encrypt(&out, to, signer, &openpgp.FileHints{IsBinary: true}, config)
	if err != nil {
		return "", err
	}
	if _, err := writer.Write(data); err != nil {
		return "", err
	}
	if err := writer.Close(); err != nil {
		return "", err
	}
	return crypto.NewPGPMessage(out.Bytes()).GetArmored()
}

// Decryption is a decrypted message and what its signature (if any) said. Verification is
// nil when there were no keys to check a signature with.
type Decryption struct {
	Data         []byte
	Verification *Verification
}

// Decrypt decrypts an armored PGP MESSAGE with private keys (JSON array), checking a signature
// inside against public keys (JSON array; "[]" for none).
func Decrypt(privateKeysJSON string, verifyKeysJSON string, armoredMessage string) (*Decryption, error) {
	ring, err := keyRing(privateKeysJSON)
	if err != nil {
		return nil, errors.New("no PGP key here to decrypt it with")
	}
	message, err := crypto.NewPGPMessageFromArmored(armoredMessage)
	if err != nil {
		return nil, err
	}
	verify, _ := keyRing(verifyKeysJSON)
	explicit, err := helper.DecryptExplicitVerify(message, ring, verify, crypto.GetUnixTime())
	if err != nil {
		return nil, err
	}
	result := &Decryption{Data: explicit.Message.GetBinary()}
	switch {
	case verify == nil:
		result.Verification = nil
	case explicit.SignatureVerificationError != nil:
		result.Verification = verification(*explicit.SignatureVerificationError)
	default:
		result.Verification = &Verification{Valid: true, Signed: true}
	}
	return result, nil
}

// knows: whether any of these key IDs (primary or subkey) is in the ring.
func knows(ring *crypto.KeyRing, ids []uint64) bool {
	have := map[uint64]bool{}
	for _, key := range ring.GetKeys() {
		entity := key.GetEntity()
		have[entity.PrimaryKey.KeyId] = true
		for _, sub := range entity.Subkeys {
			have[sub.PublicKey.KeyId] = true
		}
	}
	for _, id := range ids {
		if have[id] {
			return true
		}
	}
	return false
}

func jsonEscape(text string) string {
	encoded, _ := json.Marshal(text)
	return string(encoded[1 : len(encoded)-1])
}

// Cleartext is a cleartext-signed message ("BEGIN PGP SIGNED MESSAGE"): its text, and what
// its signature said.
type Cleartext struct {
	Text         string
	Verification *Verification
}

// VerifyCleartext reads a cleartext-signed message and checks its signature against public
// keys (JSON array; "[]" for none). The text comes back even when the signer isn't known.
func VerifyCleartext(publicKeysJSON string, armored string) (*Cleartext, error) {
	message, err := crypto.NewClearTextMessageFromArmored(armored)
	if err != nil {
		return nil, err
	}
	result := &Cleartext{Text: message.GetString()}
	unknown := &Verification{Signed: true, Problem: "signed with a key that isn't known here"}
	ring, err := keyRing(publicKeysJSON)
	if err != nil {
		result.Verification = unknown
		return result, nil
	}
	signature := crypto.NewPGPSignature(message.GetBinarySignature())
	if issuers, ok := signature.GetSignatureKeyIDs(); ok && !knows(ring, issuers) {
		result.Verification = unknown
		return result, nil
	}
	// The helper checks it as the standard says: line endings made CRLF, trailing spaces ignored.
	_, err = helper.VerifyCleartextMessage(ring, armored, crypto.GetUnixTime())
	result.Verification = verification(err)
	return result, nil
}
