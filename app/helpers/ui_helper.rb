# Shared UI vocabulary (application-ui-experience): helpers that keep the
# visual language in one place — badges, buttons, inputs, form fields — so
# views stay readable and the presentation stays consistent. Status badges
# always pair tone with a text label (never color alone).
module UiHelper
  STATUS_TONES = {
    "succeeded" => :success, "active" => :success,
    "pending" => :warning, "stale" => :warning, "invited" => :warning,
    "failed" => :danger, "disabled" => :danger, "cancelled" => :danger,
    "running" => :info, "draft" => :info, "archived" => :info
  }.freeze

  BADGE_TONES = {
    success: "bg-success-soft text-success",
    warning: "bg-warning-soft text-warning",
    danger: "bg-danger-soft text-danger",
    info: "bg-info-soft text-info",
    neutral: "bg-surface-muted text-content-secondary"
  }.freeze

  BUTTON_KINDS = {
    primary: "bg-brand text-white hover:bg-brand-hover",
    secondary: "border border-surface-border bg-surface text-content hover:bg-surface-muted",
    danger: "bg-danger text-white hover:opacity-90"
  }.freeze

  INPUT_CLASSES = "w-full rounded-md border bg-surface px-3 py-2 text-sm text-content " \
                  "placeholder:text-content-muted focus:outline-none focus:ring-2 focus:ring-ring/40".freeze

  def ui_badge(text, kind: :neutral)
    tag.span(text, class: "inline-flex items-center rounded-full px-2 py-0.5 text-xs font-medium #{BADGE_TONES.fetch(kind)}")
  end

  def ui_status_badge(status)
    ui_badge(status.to_s.humanize, kind: STATUS_TONES.fetch(status.to_s, :neutral))
  end

  def ui_button(label, path, kind: :primary, **options)
    link_to label, path,
            class: "inline-flex items-center justify-center rounded-md px-3 py-2 text-sm font-medium " \
                   "transition-colors #{BUTTON_KINDS.fetch(kind)}",
            **options
  end

  def ui_input(form, attribute, as: :text_field, **options)
    invalid = form.object.respond_to?(:errors) && form.object.errors[attribute].any?
    classes = "#{INPUT_CLASSES} #{invalid ? 'border-danger' : 'border-surface-border'}"
    if as == :select
      choices = options.delete(:collection)
      form.select(attribute, choices, options, class: classes)
    else
      form.public_send(as, attribute, **options, class: classes)
    end
  end

  def ui_form_field(form, attribute, label: nil, &block)
    errors = form.object.errors.full_messages_for(attribute) if form.object.respond_to?(:errors)
    tag.div(class: "flex flex-col gap-1") do
      safe_join(
        [
          form.label(attribute, label, class: "text-sm font-medium text-content"),
          capture(&block),
          (tag.p(errors.to_sentence, class: "text-sm text-danger") if errors&.any?)
        ].compact
      )
    end
  end
end
