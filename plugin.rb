# frozen_string_literal: true

# name: digest-downgrader-counter
# about: After a user receives their first digest email (as tracked by this plugin), if digest is DOWNGRADE_FROM_MINUTES, switch to weekly; also keep a per-user digest counter.
# version: 1.3.5
# authors: you

after_initialize do
  # ============================================================
  # CONFIG (EDIT HERE)
  # ============================================================

  ENABLED = true

  # Digest frequency values (minutes)
  WEEKLY_MINUTES = 7 * 24 * 60  # 10080

  # When a user's digest_after_minutes equals this value (on their first digest),
  # downgrade it to WEEKLY_MINUTES.
  DOWNGRADE_FROM_MINUTES = 2880

  # Per-user custom fields
  CF_FIRST_DIGEST_TS = "digest_first_send_timestamp" # ISO8601 UTC string
  CF_DIGEST_COUNT    = "digest_sent_counter"         # integer stored as string

  # Optional logging
  LOG_ACTIONS = true

  # ============================================================
  # IMPLEMENTATION
  # ============================================================

  require_dependency "email/sender"

  module ::DigestDowngraderCounter
  end

  module ::DigestDowngraderCounter::EmailSenderPatch
    def send(*args, **kwargs)
      result = super

      begin
        return result unless defined?(ENABLED) && ENABLED

        # Email::Sender uses @email_type and @user internally
        return result unless defined?(@email_type) && @email_type.to_s == "digest"
        return result unless defined?(@user) && @user.is_a?(User)

        user = @user
        return result if user.user_option.nil?

        # Lock + transaction to avoid counter races
        User.transaction do
          u = User.lock.find(user.id)
          uo = u.user_option
          break if uo.nil?

          fields = u.custom_fields || {}

          # 1) Increment digest counter for EVERY digest send
          new_count = fields[CF_DIGEST_COUNT].to_i + 1
          fields[CF_DIGEST_COUNT] = new_count.to_s

          # 2) Set first digest timestamp if missing
          is_first_digest_for_plugin = fields[CF_FIRST_DIGEST_TS].blank?
          if is_first_digest_for_plugin
            fields[CF_FIRST_DIGEST_TS] = Time.now.utc.iso8601
          end

          # Save custom fields
          u.custom_fields = fields
          u.save_custom_fields(true)

          # 3) On first digest only, if digest is DOWNGRADE_FROM_MINUTES => switch to WEEKLY
          if is_first_digest_for_plugin && uo.digest_after_minutes.to_i == DOWNGRADE_FROM_MINUTES
            uo.update!(digest_after_minutes: WEEKLY_MINUTES)

            if defined?(LOG_ACTIONS) && LOG_ACTIONS
              Rails.logger.info(
                "[digest-downgrader-counter] user_id=#{u.id} #{DOWNGRADE_FROM_MINUTES}->#{WEEKLY_MINUTES} after first digest; digest_sent_counter=#{new_count}"
              )
            end
          else
            if defined?(LOG_ACTIONS) && LOG_ACTIONS
              Rails.logger.info(
                "[digest-downgrader-counter] user_id=#{u.id} digest sent; digest_sent_counter=#{new_count}"
              )
            end
          end
        end
      rescue => e
        Rails.logger.warn("[digest-downgrader-counter] error=#{e.class} msg=#{e.message}")
      end

      result
    end
  end

  ::Email::Sender.prepend(::DigestDowngraderCounter::EmailSenderPatch)
end
