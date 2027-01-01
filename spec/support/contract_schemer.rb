# frozen_string_literal: true

# CYRA-638 — un contratto si giudica con le regole che DICHIARA.
#
# I nostri schemi dichiarano i `pattern` in ECMA-262, dove `^` e `$` legano l'intera stringa.
# `JSONSchemer.schema` senza `regexp_resolver` usa invece la semantica Ruby, dove sono ancore di RIGA:
# un valore giusto seguito da un a capo e da qualunque altro testo passa per buono. Un controllo che
# dice di verificare il contratto e lo verifica con altre regole è verde e non verifica niente — ed è
# il tipo di verde che nessuno va a riaprire.
#
# The rule lives here and nowhere else: with a copy in each contract spec, a fix reached one and not the others.
module ContractSchemer
  def contract_errors(schema, definition, document)
    validator = JSONSchemer.schema(
      { "$schema" => schema.fetch("$schema"),
        "$defs" => schema.fetch("$defs"),
        "$ref" => "#/$defs/#{definition}" },
      regexp_resolver: "ecma"
    )
    validator.validate(document).to_a
  end
end

RSpec.configure { |config| config.include ContractSchemer }
