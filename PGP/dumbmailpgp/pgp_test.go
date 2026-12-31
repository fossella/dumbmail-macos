package dumbmailpgp

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"strings"
	"testing"

	"github.com/ProtonMail/go-crypto/openpgp/clearsign"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	"github.com/ProtonMail/gopenpgp/v2/crypto"
)

func list(keys ...string) string { b, _ := json.Marshal(keys); return string(b) }

func TestRoundTrips(t *testing.T) {
	ann, err := GenerateKey("Ann Example", "Ann@Example.com")
	if err != nil {
		t.Fatal(err)
	}
	bob, _ := GenerateKey("Bob", "bob@example.com")
	annPublic, _ := PublicKey(ann)
	bobPublic, _ := PublicKey(bob)

	info, err := Info(ann)
	if err != nil || !info.IsPrivate || info.IsLocked || !info.CanEncrypt || info.Emails != "ann@example.com" || info.Name != "Ann Example" || len(info.Fingerprint) < 40 {
		t.Fatalf("info: %+v %v", info, err)
	}
	if pub, _ := Info(annPublic); pub.IsPrivate || pub.Fingerprint != info.Fingerprint {
		t.Fatalf("public info: %+v", pub)
	}

	// Detached signatures, as PGP/MIME uses them.
	data := []byte("Content-Type: text/plain\r\n\r\nHello Bob,\r\nFrom the start.\r\n")
	sig, err := SignDetached(ann, data)
	if err != nil || !strings.Contains(sig.Armored, "BEGIN PGP SIGNATURE") || !strings.HasPrefix(sig.Micalg, "pgp-sha") {
		t.Fatalf("sign: %+v %v", sig, err)
	}
	t.Logf("micalg %s", sig.Micalg)
	if v := VerifyDetached(list(annPublic), data, sig.Armored); !v.Valid {
		t.Fatalf("verify: %+v", v)
	}
	tampered := []byte(strings.Replace(string(data), "Bob", "Rob", 1))
	if v := VerifyDetached(list(annPublic), tampered, sig.Armored); v.Valid || !v.Signed {
		t.Fatalf("tampered: %+v", v)
	}
	if v := VerifyDetached(list(bobPublic), data, sig.Armored); v.Valid || !strings.Contains(v.Problem, "isn't known") {
		t.Fatalf("other key: %+v", v)
	}

	// Encrypted to Bob, signed by Ann.
	armored, err := Encrypt(list(bobPublic), ann, data)
	if err != nil || !strings.Contains(armored, "BEGIN PGP MESSAGE") {
		t.Fatal(err)
	}
	out, err := Decrypt(list(bob), list(annPublic), armored)
	if err != nil || string(out.Data) != string(data) || out.Verification == nil || !out.Verification.Valid {
		t.Fatalf("decrypt: %+v %v", out, err)
	}
	if out, _ := Decrypt(list(bob), "[]", armored); out.Verification != nil {
		t.Fatalf("no verify keys: %+v", out.Verification)
	}
	if out, _ := Decrypt(list(bob), list(bobPublic), armored); out.Verification.Valid {
		t.Fatalf("signed by someone else: %+v", out.Verification)
	}
	if _, err := Decrypt(list(ann), "[]", armored); err == nil {
		t.Fatal("decrypted with the wrong key")
	}
	// Encrypted, not signed.
	plainArmored, _ := Encrypt(list(bobPublic, annPublic), "", data)
	if out, err := Decrypt(list(ann), list(annPublic), plainArmored); err != nil || out.Verification.Signed {
		t.Fatalf("unsigned: %+v %v", out, err)
	}

	// Autocrypt-style: binary public key and back.
	binary, err := PublicKeyBinary(ann)
	if err != nil {
		t.Fatal(err)
	}
	back, err := ArmorBinaryKey(binary)
	if err != nil {
		t.Fatal(err)
	}
	if info2, _ := Info(back); info2.Fingerprint != info.Fingerprint || info2.IsPrivate {
		t.Fatalf("binary round trip: %+v", info2)
	}

	// Import with a passphrase.
	key, _ := crypto.NewKeyFromArmored(ann)
	locked, _ := key.Lock([]byte("secret words"))
	lockedArmored, _ := locked.Armor()
	if i, _ := Info(lockedArmored); !i.IsLocked {
		t.Fatal("not locked")
	}
	if _, err := Unlock(lockedArmored, "wrong"); err == nil {
		t.Fatal("unlocked with the wrong passphrase")
	}
	unlocked, err := Unlock(lockedArmored, "secret words")
	if err != nil {
		t.Fatal(err)
	}
	if i, _ := Info(unlocked); i.IsLocked {
		t.Fatal("still locked")
	}
	if _, err := SignDetached(unlocked, data); err != nil {
		t.Fatal("can't sign with the unlocked key")
	}
}

func TestCleartext(t *testing.T) {
	ann, _ := GenerateKey("Ann", "ann@example.com")
	bob, _ := GenerateKey("Bob", "bob@example.com")
	annPublic, _ := PublicKey(ann)
	bobPublic, _ := PublicKey(bob)
	// Signed as gpg does (go-crypto's clearsign, which dash-escapes; GopenPGP's own
	// SignCleartextMessage doesn't, so its output with a "-" line can't be verified).
	key, _ := crypto.NewKeyFromArmored(ann)
	text := "Hello Bob,\n- a line starting with a dash\nFrom the start.  \n"
	var buffer bytes.Buffer
	writer, err := clearsign.Encode(&buffer, key.GetEntity().PrivateKey, nil)
	if err != nil {
		t.Fatal(err)
	}
	writer.Write([]byte(text))
	writer.Close()
	armored := buffer.String()
	if !strings.Contains(armored, "\n- - a line") {
		t.Fatalf("not dash-escaped: %q", armored)
	}
	got, err := VerifyCleartext(list(annPublic), armored)
	if err != nil || !got.Verification.Valid || !strings.Contains(got.Text, "- a line starting with a dash") {
		t.Fatalf("verify: %+v %+v %v", got, got.Verification, err)
	}
	// CRLF in transit doesn't break it.
	if got, _ := VerifyCleartext(list(annPublic), strings.ReplaceAll(armored, "\n", "\r\n")); !got.Verification.Valid {
		t.Fatalf("crlf: %+v", got.Verification)
	}
	tampered := strings.Replace(armored, "Hello Bob", "Hello Rob", 1)
	if got, _ := VerifyCleartext(list(annPublic), tampered); got.Verification.Valid || !got.Verification.Signed || strings.Contains(got.Verification.Problem, "isn't known") {
		t.Fatalf("tampered: %+v", got.Verification)
	}
	if got, _ := VerifyCleartext(list(bobPublic), armored); got.Verification.Valid || !strings.Contains(got.Verification.Problem, "isn't known") || !strings.Contains(got.Text, "Hello Bob") {
		t.Fatalf("unknown signer: %+v", got.Verification)
	}
	if got, _ := VerifyCleartext("[]", armored); !strings.Contains(got.Verification.Problem, "isn't known") {
		t.Fatalf("no keys: %+v", got.Verification)
	}
}

// encryptedTo: the algorithms of the subkeys a message is encrypted to.
func encryptedTo(t *testing.T, armored string, keys ...string) []packet.PublicKeyAlgorithm {
	message, err := crypto.NewPGPMessageFromArmored(armored)
	if err != nil {
		t.Fatal(err)
	}
	ids, _ := message.GetEncryptionKeyIDs()
	var algorithms []packet.PublicKeyAlgorithm
	for _, text := range keys {
		key, _ := crypto.NewKeyFromArmored(text)
		for _, sub := range key.GetEntity().Subkeys {
			for _, id := range ids {
				if id == sub.PublicKey.KeyId {
					algorithms = append(algorithms, sub.PublicKey.PubKeyAlgo)
				}
			}
		}
	}
	return algorithms
}

func TestQuantumSafe(t *testing.T) {
	ann, _ := GenerateKey("Ann", "ann@example.com")
	annPublic, _ := PublicKey(ann)
	if info, _ := Info(annPublic); !info.QuantumSafe || !info.CanEncrypt {
		t.Fatalf("new key: %+v", info)
	}

	// A key made before (X25519 only), upgraded: same fingerprint, mail to it now post-quantum,
	// and mail sent to it before still opens.
	old, _ := crypto.GenerateKey("Bob", "bob@example.com", "x25519", 0)
	bob, _ := old.Armor()
	bobPublic, _ := PublicKey(bob)
	before, _ := Info(bob)
	if before.QuantumSafe {
		t.Fatal("an X25519 key isn't post-quantum")
	}
	earlier, _ := Encrypt(list(bobPublic), "", []byte("from before"))
	upgraded, err := AddQuantumSubkey(bob)
	if err != nil {
		t.Fatal(err)
	}
	after, _ := Info(upgraded)
	if !after.QuantumSafe || after.Fingerprint != before.Fingerprint || after.IsLocked || !after.IsPrivate {
		t.Fatalf("upgraded: %+v", after)
	}
	if again, _ := AddQuantumSubkey(upgraded); again != upgraded {
		t.Fatal("upgrading twice changed it")
	}
	if got, err := Decrypt(list(upgraded), "[]", earlier); err != nil || string(got.Data) != "from before" {
		t.Fatalf("earlier mail: %v", err)
	}
	upgradedPublic, _ := PublicKey(upgraded)
	if _, err := AddQuantumSubkey(upgradedPublic); err == nil {
		t.Fatal("a public key can't be upgraded")
	}

	// To both: each gets the post-quantum subkey, and each can read it and check Ann's signature.
	message, err := Encrypt(list(annPublic, upgradedPublic), ann, []byte("hello"))
	if err != nil {
		t.Fatal(err)
	}
	for _, algorithm := range encryptedTo(t, message, ann, upgraded) {
		if algorithm != packet.PubKeyAlgoMlkem768X25519 {
			t.Fatalf("encrypted to algorithm %d", algorithm)
		}
	}
	for _, reader := range []string{ann, upgraded} {
		got, err := Decrypt(list(reader), list(annPublic), message)
		if err != nil || string(got.Data) != "hello" || !got.Verification.Valid {
			t.Fatalf("decrypt: %+v %v", got, err)
		}
	}

	// Signatures stay Ed25519, so apps without post-quantum support still check them.
	data := []byte("signed")
	sig, _ := SignDetached(ann, data)
	if v := VerifyDetached(list(annPublic), data, sig.Armored); !v.Valid {
		t.Fatalf("verify: %+v", v)
	}
}

// seipdVersion: the encrypted data packet's version (1: MDC; 2: AEAD, RFC 9580).
func seipdVersion(t *testing.T, armored string) int {
	message, err := crypto.NewPGPMessageFromArmored(armored)
	if err != nil {
		t.Fatal(err)
	}
	packets := packet.NewReader(bytes.NewReader(message.GetBinary()))
	for {
		p, err := packets.Next()
		if err != nil {
			t.Fatalf("no encrypted data packet: %v", err)
		}
		if se, ok := p.(*packet.SymmetricallyEncrypted); ok {
			return se.Version
		}
	}
}

func TestAEAD(t *testing.T) {
	ann, _ := GenerateKey("Ann", "ann@example.com")
	annPublic, _ := PublicKey(ann)
	bob, _ := GenerateKey("Bob", "bob@example.com")
	bobPublic, _ := PublicKey(bob)
	// A key that doesn't say it reads AEAD (as GnuPG's never do).
	old, _ := crypto.GenerateKey("Carol", "carol@example.com", "x25519", 0)
	carol, _ := old.Armor()
	carolPublic, _ := PublicKey(carol)

	// Keys made here: AEAD, and each reads it and checks Ann's signature.
	both, err := Encrypt(list(annPublic, bobPublic), ann, []byte("aead"))
	if err != nil {
		t.Fatal(err)
	}
	if v := seipdVersion(t, both); v != 2 {
		t.Fatalf("keys made here: SEIPD v%d, want 2", v)
	}
	for _, reader := range []string{ann, bob} {
		got, err := Decrypt(list(reader), list(annPublic), both)
		if err != nil || string(got.Data) != "aead" || !got.Verification.Valid {
			t.Fatalf("decrypt AEAD: %+v %v", got, err)
		}
	}

	// Anyone whose key doesn't say so: v1 (MDC) for everyone, and it still opens.
	mixed, _ := Encrypt(list(annPublic, carolPublic), ann, []byte("mdc"))
	if v := seipdVersion(t, mixed); v != 1 {
		t.Fatalf("with an older key: SEIPD v%d, want 1", v)
	}
	for _, reader := range []string{ann, carol} {
		if got, err := Decrypt(list(reader), list(annPublic), mixed); err != nil || string(got.Data) != "mdc" || !got.Verification.Valid {
			t.Fatalf("decrypt v1: %+v %v", got, err)
		}
	}

	// Changed in transit: refused, whichever version.
	for _, armored := range []string{both, mixed} {
		message, _ := crypto.NewPGPMessageFromArmored(armored)
		binary := message.GetBinary()
		binary[len(binary)-5] ^= 1
		tampered, _ := crypto.NewPGPMessage(binary).GetArmored()
		if _, err := Decrypt(list(ann), list(annPublic), tampered); err == nil {
			t.Fatal("a tampered message opened")
		}
	}
}

// gpg runs GnuPG with its own home in dir; output and whether it succeeded.
func gpg(dir string, input []byte, args ...string) (string, bool) {
	cmd := exec.Command("gpg", append([]string{"--homedir", dir, "--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase", ""}, args...)...)
	cmd.Stdin = bytes.NewReader(input)
	out, err := cmd.CombinedOutput()
	return string(out), err == nil
}

// With GnuPG (if it's installed): it never advertises AEAD (SEIPD v2), so mail to a GnuPG key is
// v1 and GnuPG opens it.
func TestGnuPG(t *testing.T) {
	if _, err := exec.LookPath("gpg"); err != nil {
		t.Skip("GnuPG not installed")
	}
	dir, _ := os.MkdirTemp("/tmp", "dm-gpg-") // short: gpg-agent's socket path has a length limit
	defer func() { exec.Command("gpgconf", "--homedir", dir, "--kill", "all").Run(); os.RemoveAll(dir) }()
	if out, ok := gpg(dir, nil, "--quick-generate-key", "Dave <dave@example.com>", "ed25519", "default", "never"); !ok {
		t.Fatalf("gpg keygen: %s", out)
	}
	if out, ok := gpg(dir, nil, "--quick-add-key", firstFingerprint(t, dir), "cv25519", "encr", "never"); !ok {
		t.Fatalf("gpg subkey: %s", out)
	}
	davePublic, ok := gpg(dir, nil, "--armor", "--export", "dave@example.com")
	if !ok {
		t.Fatal("gpg export")
	}
	ann, _ := GenerateKey("Ann", "ann@example.com")
	annPublic, _ := PublicKey(ann)

	message, err := Encrypt(list(davePublic, annPublic), ann, []byte("hello Dave"))
	if err != nil {
		t.Fatal(err)
	}
	if v := seipdVersion(t, message); v != 1 {
		t.Fatalf("to a GnuPG key: SEIPD v%d, want 1", v)
	}
	gpg(dir, []byte(annPublic), "--import")
	if out, ok := gpg(dir, []byte(message), "--decrypt"); !ok || !strings.Contains(out, "hello Dave") || !strings.Contains(out, "Good signature") {
		t.Fatalf("GnuPG couldn't open it: %s", out)
	}
}

func firstFingerprint(t *testing.T, dir string) string {
	out, _ := gpg(dir, nil, "--with-colons", "--list-keys")
	for _, line := range strings.Split(out, "\n") {
		if strings.HasPrefix(line, "fpr:") {
			return strings.Split(line, ":")[9]
		}
	}
	t.Fatal("no fingerprint")
	return ""
}
