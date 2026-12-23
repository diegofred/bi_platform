# I-06 — Temporary storage for uploaded CSV files.
#
# Uploads are written under a private root with a random hex token name; the
# DataSource configuration carries only the token, never a path. Path
# resolution validates the token shape and joins it under the root, so a
# tampered configuration can never address a file outside the store (no
# traversal, no absolute paths). Files are deleted by the ingestion pipeline
# once their batch reaches a terminal state (Orchestrator cleanup hook), and
# a missing file simply fails the next sync with a safe error.
class CsvUploadStore
  TOKEN_RE = /\A[0-9a-f]{32}\z/
  MAX_FILE_BYTES = 10 * 1024 * 1024
  MAX_ROWS = 100_000

  class << self
    def root
      @root ||= Rails.root.join("tmp/csv_uploads")
    end

    # Writes the upload under a fresh token name and returns the token.
    def store(io)
      root.mkpath
      token = SecureRandom.hex(16)
      root.join("#{token}.csv").binwrite(io.read)
      token
    end

    # Resolves a token to its file path; an invalid token is an ArgumentError,
    # never a filesystem access.
    def path_for(token)
      raise ArgumentError, "invalid upload token" unless token.to_s.match?(TOKEN_RE)

      root.join("#{token}.csv")
    end

    def exists?(token)
      path_for(token)&.exist?
    rescue ArgumentError
      false
    end

    def delete(token)
      path_for(token).delete
    rescue ArgumentError, Errno::ENOENT
      nil
    end

    # Clears the whole store (test support and maintenance only).
    def clear!
      root.children.each(&:delete) if root.exist?
    end
  end
end
