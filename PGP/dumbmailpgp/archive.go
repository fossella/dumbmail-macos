package dumbmailpgp

// Backups with a passphrase (dumbmail's File ▸ Back Up Everything…): a folder as one tar
// archive, encrypted with a passphrase the way `gpg --symmetric` does it (AES-256, the
// passphrase stretched with iterated and salted SHA-256, integrity-protected), so
//
//	gpg --decrypt "dumbmail Backup ….tar.gpg" | tar -x
//
// opens it without dumbmail. Both directions stream, so a backup of many gigabytes never
// has to fit in memory.

import (
	"archive/tar"
	gocrypto "crypto"
	_ "crypto/sha256"
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/ProtonMail/go-crypto/openpgp"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	"github.com/ProtonMail/go-crypto/openpgp/s2k"
)

// archiveConfig is what gpg (2.2 and later) reads: no AEAD, no Argon2.
func archiveConfig() *packet.Config {
	return &packet.Config{
		DefaultCipher:          packet.CipherAES256,
		DefaultHash:            gocrypto.SHA256,
		DefaultCompressionAlgo: packet.CompressionNone,
		S2KConfig: &s2k.Config{
			S2KMode:  s2k.IteratedSaltedS2K,
			Hash:     gocrypto.SHA256,
			S2KCount: 65011712,
		},
	}
}

// SealFolder writes the folder (and everything in it, under its own name) to outPath as a
// passphrase-encrypted tar archive. A half-written file is removed if anything goes wrong.
func SealFolder(folder, outPath, passphrase string) (err error) {
	if passphrase == "" {
		return errors.New("a passphrase is needed")
	}
	out, err := os.OpenFile(outPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer func() {
		if closeErr := out.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			os.Remove(outPath)
		}
	}()
	hints := &openpgp.FileHints{IsBinary: true, FileName: filepath.Base(folder) + ".tar"}
	plain, err := openpgp.SymmetricallyEncrypt(out, []byte(passphrase), hints, archiveConfig())
	if err != nil {
		return err
	}
	archive := tar.NewWriter(plain)
	base := filepath.Base(folder)
	walkErr := filepath.WalkDir(folder, func(file string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() && !info.IsDir() {
			return nil // no links or devices
		}
		relative, err := filepath.Rel(folder, file)
		if err != nil {
			return err
		}
		header, err := tar.FileInfoHeader(info, "")
		if err != nil {
			return err
		}
		header.Name = path.Join(base, filepath.ToSlash(relative))
		if info.IsDir() {
			header.Name += "/"
		}
		header.Uname, header.Gname, header.Uid, header.Gid = "", "", 0, 0
		if err := archive.WriteHeader(header); err != nil {
			return err
		}
		if info.IsDir() {
			return nil
		}
		source, err := os.Open(file)
		if err != nil {
			return err
		}
		defer source.Close()
		_, err = io.Copy(archive, source)
		return err
	})
	if walkErr != nil {
		return walkErr
	}
	if err := archive.Close(); err != nil {
		return err
	}
	return plain.Close()
}

// SealFile encrypts one file the same way (gpg --symmetric), so
//
//	gpg --decrypt 0001-0042.mbox.gpg > 0001-0042.mbox
//
// opens it. Automatic backups seal each month of mail on its own, so a month that hasn't
// changed can be shared with the backup before. A half-written file is removed if anything
// goes wrong.
func SealFile(inPath, outPath, passphrase string) (err error) {
	if passphrase == "" {
		return errors.New("a passphrase is needed")
	}
	in, err := os.Open(inPath)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(outPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer func() {
		if closeErr := out.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			os.Remove(outPath)
		}
	}()
	hints := &openpgp.FileHints{IsBinary: true, FileName: strings.TrimSuffix(filepath.Base(outPath), ".gpg")}
	plain, err := openpgp.SymmetricallyEncrypt(out, []byte(passphrase), hints, archiveConfig())
	if err != nil {
		return err
	}
	if _, err := io.Copy(plain, in); err != nil {
		return err
	}
	return plain.Close()
}

// ErrWrongPassphrase is what OpenArchive gives for a passphrase that doesn't open it.
var ErrWrongPassphrase = errors.New("wrong passphrase")

// OpenArchive decrypts a SealFolder archive into destination (which must exist) and returns
// the path of the folder it held. Nothing is written outside destination; a damaged or
// tampered archive is an error (and what was written so far is left for the caller to remove).
func OpenArchive(archivePath, destination, passphrase string) (string, error) {
	in, err := os.Open(archivePath)
	if err != nil {
		return "", err
	}
	defer in.Close()
	tried := false
	prompt := func(keys []openpgp.Key, symmetric bool) ([]byte, error) {
		if tried || !symmetric {
			return nil, ErrWrongPassphrase
		}
		tried = true
		return []byte(passphrase), nil
	}
	message, err := openpgp.ReadMessage(in, nil, prompt, archiveConfig())
	if err != nil {
		if errors.Is(err, ErrWrongPassphrase) || strings.Contains(err.Error(), "incorrect key") {
			return "", ErrWrongPassphrase
		}
		return "", err
	}
	root, err := filepath.Abs(destination)
	if err != nil {
		return "", err
	}
	top := ""
	archive := tar.NewReader(message.UnverifiedBody)
	for {
		header, err := archive.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return "", err
		}
		name := path.Clean(strings.TrimPrefix(header.Name, "/"))
		if name == "." || name == ".." || strings.HasPrefix(name, "../") {
			return "", errors.New("the archive names a file outside its folder")
		}
		target := filepath.Join(root, filepath.FromSlash(name))
		if !strings.HasPrefix(target, root+string(os.PathSeparator)) {
			return "", errors.New("the archive names a file outside its folder")
		}
		if top == "" {
			top = filepath.Join(root, strings.SplitN(name, "/", 2)[0])
		}
		switch header.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(target, 0o700); err != nil {
				return "", err
			}
		case tar.TypeReg:
			if err := os.MkdirAll(filepath.Dir(target), 0o700); err != nil {
				return "", err
			}
			file, err := os.OpenFile(target, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
			if err != nil {
				return "", err
			}
			_, copyErr := io.Copy(file, archive)
			closeErr := file.Close()
			if copyErr != nil {
				return "", copyErr
			}
			if closeErr != nil {
				return "", closeErr
			}
		}
	}
	// Reading to the end checks the integrity code; a tampered archive fails here.
	if _, err := io.Copy(io.Discard, message.UnverifiedBody); err != nil {
		return "", err
	}
	if message.SignatureError != nil {
		return "", message.SignatureError
	}
	if top == "" {
		return "", errors.New("the archive is empty")
	}
	return top, nil
}
