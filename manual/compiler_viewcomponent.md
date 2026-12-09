## ViewComponent

Generates signatures for slots declared with ViewComponent's `renders_one`
and `renders_many`. [ViewComponent slots guide](https://viewcomponent.org/guide/slots.html)

Add `gem "view_component"` and `gem "boba", require: false` to your Rails app's Gemfile.
Select the compiler in `sorbet/tapioca/config.yml`.

~~~yaml
dsl:
  only:
    - ViewComponent
~~~

Run `bin/tapioca dsl --only ViewComponent`. Tapioca discovers named components
after Rails loads the application, including namespaced components outside `app/components`.
Run `bin/tapioca gem view_component` for the gem's own types.

The following component declares a slot with a typed constructor.

~~~rb
class Panel < ViewComponent::Base
  class Heading < ViewComponent::Base
    extend T::Sig

    sig { params(title: String).void }
    def initialize(title:); end
  end

  renders_one :heading, "Heading"
end
~~~

Tapioca generates this RBI for `Panel`.

~~~rbi
class Panel
  include GeneratedSlotMethods

  sig { params(title: ::String, block: T.untyped).returns(::ViewComponent::Slot) }
  def with_heading(title:, &block); end

  sig { params(content: T.anything).returns(T.self_type) }
  def with_heading_content(content); end

  module GeneratedSlotMethods
    sig { returns(T.nilable(::ViewComponent::Slot)) }
    def heading; end

    sig { returns(T::Boolean) }
    def heading?; end
  end
end
~~~

Supports ViewComponent 3.23.2–3.27 and 4.x with Ruby 3.3–4.0 and Tapioca 0.20.0.
Tested with ViewComponent 3.23.2 and 4.0.0 on Rails 8.0, and with ViewComponent
3.27.0 and 4.25.0 on Rails 8.1. Boba's standard test suite uses the ViewComponent
version in its development bundle.

In ViewComponent 4, an unset slot with a public or protected `default_<slot>` method
returns a slot wrapper. A collection with a default can return either a wrapper or
an array of wrappers. ViewComponent 3 does not use defaults when reading slots.

Individual setters return a slot wrapper and content helpers return the enclosing
component. ViewComponent delegates component-specific calls through wrappers at runtime.
ViewComponent defines content helpers even when the renderable requires
arguments. Calling the helper in that case raises unless the setter supplies those
arguments. Non-polymorphic collection setters return arrays of wrappers. They require
a mappable collection at runtime, even though the generated method defaults it to nil.

Constructor and callable signatures preserve required and optional arguments.
Optional defaults use Tapioca's `T.unsafe(nil)` placeholder because Ruby reflection
exposes optionality without evaluating the default expression. Unsigned parameters,
unresolvable renderables, and heterogeneous bulk collection entries use untyped types.
