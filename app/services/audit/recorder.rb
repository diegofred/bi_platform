# H-01 — Audit recording service (plan §21.1). One entry point for every
# audited action so the trail stays uniform:
#
#   Audit::Recorder.record(
#     organization: Current.organization, user: Current.user,
#     action: "data_source.created", resource: @data_source,
#     metadata: { name: @data_source.name }
#   )
#
# Rules the item fixes:
# - Best-effort (AC 3): a failed audit write is logged and swallowed — it
#   must never break the primary action.
# - No sensitive payloads (AC 2): metadata is sanitized before persistence —
#   keys that look secret-bearing are dropped, only JSON-safe scalars (and
#   arrays of them) survive, and long strings are truncated. Callers pass
#   ids, names and counts only; the sanitizer is the backstop.
module Audit
  class Recorder
    # Anything that smells like a secret is dropped regardless of value.
    SENSITIVE_KEY_RE = /password|secret|token|credential|authorization|api_key|private_key/i
    # Bounded metadata: no unbounded strings in the trail.
    MAX_VALUE_LENGTH = 500

    class << self
      def record(organization:, action:, user: nil, resource: nil, metadata: {})
        AuditEvent.create!(
          organization_id: organization_id(organization),
          user_id: user&.id,
          action: action.to_s,
          resource_type: resource_type(resource),
          resource_id: resource.respond_to?(:id) ? resource.id : nil,
          metadata: sanitize(metadata)
        )
      rescue StandardError => e
        Rails.logger.warn("[audit] recording failed for action=#{action}: #{e.class}")
        nil
      end

      private

      def organization_id(organization)
        organization.is_a?(Organization) ? organization.id : organization
      end

      def resource_type(resource)
        resource.is_a?(ApplicationRecord) ? resource.class.name : nil
      end

      # Drops secret-looking keys, keeps only scalars and arrays of scalars,
      # truncates long strings. Non-conforming values are dropped entirely
      # rather than coerced — the trail must never guess at content.
      def sanitize(metadata)
        return {} unless metadata.is_a?(Hash)

        metadata.reject { |key, _| key.to_s.match?(SENSITIVE_KEY_RE) }
                .filter_map do |key, value|
          clean = clean_value(value)
          # nil means "dropped", but false is a legitimate value — compare
          # against nil explicitly.
          [ key.to_s, clean ] unless clean.nil?
        end.to_h
      end

      def clean_value(value)
        case value
        when String then value[0, MAX_VALUE_LENGTH]
        when Numeric, true, false then value
        when nil then nil
        when Array
          # compact, not filter_map: filter_map would also drop false.
          value.map { |item| clean_value(item) }.compact if value.all? { |item| scalar?(item) }
        end
      end

      def scalar?(value)
        value.is_a?(String) || value.is_a?(Numeric) || [ true, false ].include?(value)
      end
    end
  end
end
