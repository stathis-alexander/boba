# typed: strict
# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rails"
require "view_component"

module Tapioca
  module Dsl
    module Compilers
      class ViewComponentSpec < ::DslSpec
        describe "Tapioca::Dsl::Compilers::ViewComponent" do
          it "gathers named components even when they have no slots" do
            add_ruby_file("empty.rb", <<~RUBY)
              Class.new(ViewComponent::Base)

              module Widgets
                class Empty < ViewComponent::Base; end
                class Plain; end
              end
            RUBY

            assert_equal(["Widgets::Empty"], gathered_constants)
            assert_equal("# typed: strong\n", rbi_for("Widgets::Empty"))
          end

          it "generates the full content-only API and uses ViewComponent's return values" do
            add_ruby_file("card.rb", <<~RUBY)
              class Card < ViewComponent::Base
                renders_one :heading
                renders_many :people

                def call
                  ""
                end
              end
            RUBY

            assert_equal(<<~RBI, rbi_for(:Card))
              # typed: strong

              class Card
                include GeneratedSlotMethods

                sig { params(args: T.untyped, kwargs: T.untyped, block: T.untyped).returns(::ViewComponent::Slot) }
                def with_heading(*args, **kwargs, &block); end

                sig { params(content: T.anything).returns(T.self_type) }
                def with_heading_content(content); end

                sig { params(collection_args: T::Enumerable[T.untyped], block: T.untyped).returns(T::Array[::ViewComponent::Slot]) }
                def with_people(collection_args = T.unsafe(nil), &block); end

                sig { params(args: T.untyped, kwargs: T.untyped, block: T.untyped).returns(::ViewComponent::Slot) }
                def with_person(*args, **kwargs, &block); end

                sig { params(content: T.anything).returns(T.self_type) }
                def with_person_content(content); end

                module GeneratedSlotMethods
                  sig { returns(T.nilable(::ViewComponent::Slot)) }
                  def heading; end

                  sig { returns(T::Boolean) }
                  def heading?; end

                  sig { returns(T::Array[::ViewComponent::Slot]) }
                  def people; end

                  sig { returns(T::Boolean) }
                  def people?; end
                end
              end
            RBI

            card = Object.const_get(:Card).new
            card.render_in(ActionView::Base.empty)
            assert_nil(card.heading)
            refute(card.heading?)
            assert_empty(card.people)
            refute(card.people?)
            assert_same(card, card.with_heading_content(123))
            assert_instance_of(::ViewComponent::Slot, card.heading)
            assert(card.heading?)
            person = card.with_person
            assert_instance_of(::ViewComponent::Slot, person)
            people = card.with_people([{}, []])
            assert_equal(2, people.size)
            people.each { |slot| assert_instance_of(::ViewComponent::Slot, slot) }
            assert_equal([person, *people], card.people)
            assert_same(card, card.with_person_content("another"))
            assert(card.people?)
          end

          it "reflects real setter names and the signatures of constructors and callables" do
            add_ruby_file("widgets.rb", <<~RUBY)
              module Widgets
                class LabelBase < ViewComponent::Base
                  extend T::Sig

                  sig do
                    params(text: String, count: Integer, icons: Symbol, active: T::Boolean, flags: Float, format: T.untyped).void
                  end
                  def initialize(text, count = 1, *icons, active: true, **flags, &format)
                    raise "constructor must not run during generation"
                  end
                end

                class Label < LabelBase; end

                class Card < ViewComponent::Base
                  class Entry < ViewComponent::Base
                    def initialize(name, description = nil, category:, pinned: false); end
                  end

                  def self.opaque_factory(...)
                    raise "factory must not run during generation"
                  end

                  def self.allocate
                    raise "custom allocation must not run during generation"
                  end

                  def initialize
                    raise "component initialization must not run during generation"
                  end

                  renders_one :heading, Label
                  renders_one :pending, "Missing"
                  renders_one :footer, ->(label:, compact: false, &content) { raise "factory must not run during generation" }
                  renders_many :entries, "Entry"
                  renders_many :rows, method(:opaque_factory)
                  renders_one :action, types: {
                    label: { renders: Label, as: :show_label },
                    none: nil,
                    entry: { renders: "Entry", as: :show_entry }
                  }
                  renders_many :people, types: {
                    owner: ->(id, public: true) { raise "factory must not run during generation" },
                    guest: { renders: nil, as: "invite" }
                  }
                end
              end
            RUBY

            rbi = rbi_for("Widgets::Card")
            card = Object.const_get("Widgets::Card")
            generated = card.const_get(:GeneratedSlotMethods)
            runtime_api = card.public_instance_methods(false).grep(/\Awith_/).map(&:to_s)
            runtime_api.concat(generated.public_instance_methods(false).map(&:to_s))
            assert_equal(runtime_api.sort, rbi.scan(/^\s*def ([^\s(;]+)/).flatten.sort)

            assert_includes(rbi, "sig { params(text: ::String, count: ::Integer, icons: ::Symbol, active: T::Boolean, flags: ::Float, block: T.untyped).returns(::ViewComponent::Slot) }")
            assert_includes(rbi, "def with_heading(text, count = T.unsafe(nil), *icons, active: T.unsafe(nil), **flags, &block); end")
            assert_includes(rbi, "def with_show_label(text, count = T.unsafe(nil), *icons, active: T.unsafe(nil), **flags, &block); end")
            assert_includes(rbi, "def with_entry(name, description = T.unsafe(nil), category:, pinned: T.unsafe(nil), &block); end")
            assert_includes(rbi, "def with_show_entry(name, description = T.unsafe(nil), category:, pinned: T.unsafe(nil), &block); end")
            assert_includes(rbi, "def with_footer(label:, compact: T.unsafe(nil), &content); end")
            assert_includes(rbi, "def with_row(*args, **kwargs, &block); end")
            assert_includes(rbi, "def with_pending(*args, **kwargs, &block); end")
            assert_includes(rbi, "def with_person_owner(id, public: T.unsafe(nil), &block); end")
            assert_includes(rbi, "def with_invite(*args, **kwargs, &block); end")
            assert_includes(rbi, "def with_invite_content(content); end")
            refute_includes(rbi, "def with_people(")
            refute_includes(rbi, "def with_action(")
          end

          it "preserves inherited APIs, child string constant lookup, and user overrides" do
            add_ruby_file("family.rb", <<~RUBY)
              class Parent < ViewComponent::Base
                class Entry < ViewComponent::Base
                  def initialize(label:); end
                end

                renders_one :heading
                renders_one :entry, "Entry"
                renders_one :body
                renders_one :hidden
                renders_one :action, types: { link: { renders: nil, as: :link } }

                private :hidden, :with_hidden
                undef_method :hidden?

                def with_heading(text)
                  text
                end

                def with_link
                  :overridden
                end

                def body
                  super&.to_s
                end
              end

              class Child < Parent
                class Entry < ViewComponent::Base
                  def initialize(id, label: "entry"); end
                end

                renders_one :footer
              end

              class Grandchild < Child
                Entry = Parent::Entry
              end

              class Inherits < Parent; end
            RUBY

            parent = rbi_for(:Parent)
            assert_includes(parent, "def with_heading_content(content); end")
            assert_includes(parent, "def with_link_content(content); end")
            assert_includes(parent, "def with_hidden_content(content); end")
            refute_match(/def with_(heading|link|hidden)\(/, parent)
            refute_match(/def hidden\??;/, parent)
            assert_includes(parent, "module GeneratedSlotMethods\n")
            assert_includes(parent, "    def body; end")
            assert_includes(parent, "def with_entry(label:, &block); end")

            child = rbi_for(:Child)
            assert_includes(child, "def with_entry(id, label: T.unsafe(nil), &block); end")
            assert_includes(child, "def with_footer(*args, **kwargs, &block); end")
            refute_includes(child, "def with_entry_content(")
            refute_includes(child, "def entry;")
            assert_includes(rbi_for(:Grandchild), "def with_entry(label:, &block); end")
            assert_equal("# typed: strong\n", rbi_for(:Inherits))
          end

          it "honors the framework's redeclaration rules and the effective generated methods" do
            add_ruby_file("redeclared.rb", <<~RUBY)
              class Parent < ViewComponent::Base
                renders_one :entry
              end

              class Child < Parent
                class Replacement < ViewComponent::Base
                  def initialize(id:); end
                end

                self.registered_slots = registered_slots.except(:entry)
                renders_one :entry, Replacement
              end
            RUBY

            assert_raises(::ViewComponent::RedefinedSlotError) do
              T.unsafe(Class.new(Object.const_get(:Parent))).renders_one(:entry)
            end
            assert_includes(rbi_for(:Parent), "def with_entry(*args, **kwargs, &block); end")
            assert_includes(rbi_for(:Child), "def with_entry(id:, &block); end")
            assert_includes(rbi_for(:Child), "    def entry; end")
          end

          it "matches the running version's defaults for singular and collection getters" do
            add_ruby_file("defaults.rb", <<~RUBY)
              class Parent < ViewComponent::Base
                renders_one :body

                def call
                  ""
                end
              end

              class Defaults < Parent
                renders_many :rows
                renders_one :private_default

                protected

                def default_body
                  "default body"
                end

                def default_rows
                  "default row"
                end

                private

                def default_private_default
                  "unused"
                end
              end
            RUBY

            rbi = rbi_for(:Defaults)
            defaults = Object.const_get(:Defaults).new
            defaults.render_in(ActionView::Base.empty)
            assert_equal(rbi, rbi_for(:Defaults))
            assert_nil(defaults.private_default)
            assert_includes(rbi, "sig { returns(T.nilable(::ViewComponent::Slot)) }\n    def private_default; end")

            if ::Gem.loaded_specs.fetch("view_component").version >= ::Gem::Version.new("4.0")
              assert_instance_of(::ViewComponent::Slot, defaults.body)
              assert_instance_of(::ViewComponent::Slot, defaults.rows)
              assert(defaults.body?)
              assert(defaults.rows?)
              assert_includes(rbi, "sig { returns(::ViewComponent::Slot) }\n  def body; end")
              assert_includes(rbi, "sig { returns(T.any(::ViewComponent::Slot, T::Array[::ViewComponent::Slot])) }\n    def rows; end")
            else
              assert_nil(defaults.body)
              assert_empty(defaults.rows)
              refute(defaults.body?)
              refute(defaults.rows?)
              refute_includes(rbi, "def body;")
              assert_includes(rbi, "sig { returns(T::Array[::ViewComponent::Slot]) }\n    def rows; end")
            end

            rows = defaults.with_rows([{}, {}])
            assert_equal(rows, defaults.rows)
          end

          it "keeps Boba loadable with no access to the ViewComponent gem" do
            lib = File.expand_path("../../../../lib", __dir__)
            output, status = Open3.capture2e({ "RUBYOPT" => nil, "RUBYLIB" => nil }, ::Gem.ruby, "--disable-gems", "-I", lib, "-e", <<~RUBY)
              require "boba"
              require "tapioca/dsl/compilers/view_component"

              abort "ViewComponent or its compiler was loaded" if defined?(ViewComponent) || defined?(Tapioca)
            RUBY
            assert_predicate(status, :success?, output)
          end
        end
      end
    end
  end
end
