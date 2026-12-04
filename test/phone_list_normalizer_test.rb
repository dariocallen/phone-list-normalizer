# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/phone_list_normalizer'

class NormalizeOneTest < Minitest::Test
  def setup
    @n = PhoneListNormalizer::Normalizer.new
  end

  def e164(raw)
    @n.normalize(raw).e164
  end

  def reason(raw)
    @n.normalize(raw).reason
  end

  # --- formati che devono convergere sullo stesso numero ---

  def test_numero_gia_in_e164_resta_identico
    assert_equal '+393471234567', e164('+393471234567')
  end

  def test_separatori_vari
    ['347 123 4567', '347.123.4567', '347-123-4567', '(347) 1234567', '  3471234567  '].each do |raw|
      assert_equal '+393471234567', e164(raw), "fallito su #{raw.inspect}"
    end
  end

  def test_prefisso_internazionale_con_doppio_zero
    assert_equal '+393471234567', e164('00 39 347 123 4567')
    assert_equal '+393471234567', e164('00393471234567')
  end

  def test_prefisso_39_senza_piu_ne_zeri
    assert_equal '+393471234567', e164('393471234567')
  end

  # Confine della sola euristica della libreria: 3931234567 e' un cellulare
  # valido che inizia per 39, non un numero con prefisso internazionale.
  def test_cellulare_che_inizia_per_39_non_viene_decapitato
    assert_equal '+393931234567', e164('393 1234567')
  end

  def test_fisso_con_barra_dopo_il_prefisso_di_citta
    assert_equal '+390498765432', e164('049/8765432')
    assert_equal '+3902123456', e164('02/123456')
  end

  def test_interno_rimosso_prima_di_estrarre_le_cifre
    assert_equal '+390498765432', e164('049 8765432 int. 5')
    assert_equal '+390498765432', e164('0498765432 interno 12')
  end

  def test_tipo_numero
    assert_equal :mobile, @n.normalize('3471234567').kind
    assert_equal :landline, @n.normalize('0498765432').kind
  end

  def test_normalizzazione_idempotente
    once = e164('347 123 4567')
    assert_equal once, e164(once)
  end

  # --- scarti: sempre con motivo e valore originale ---

  def test_valore_vuoto
    assert_equal :blank, reason('')
    assert_equal :blank, reason('   ')
    assert_equal :blank, reason(nil)
  end

  def test_senza_cifre
    assert_equal :no_digits, reason('n.d.')
    assert_equal :no_digits, reason('da richiamare')
  end

  # Prendere il primo numero e buttare il secondo e' esattamente il tipo di
  # perdita silenziosa che questa libreria evita.
  def test_due_numeri_nello_stesso_campo
    result = @n.normalize('3471234567 / 3489876543')
    assert_equal :multiple_numbers, result.reason
    assert_includes result.detail, '3471234567'
    assert_includes result.detail, '3489876543'
  end

  # Separati solo da uno spazio: senza questo controllo le cifre si
  # concatenerebbero e il valore verrebbe scartato come "troppo lungo",
  # dando un motivo sbagliato a chi deve correggere la lista.
  def test_due_numeri_separati_da_uno_spazio
    result = @n.normalize('3471234567 3489876543')
    assert_equal :multiple_numbers, result.reason
    assert_includes result.detail, '3489876543'
  end

  def test_numero_estero
    assert_equal :unsupported_country, reason('+33 612345678')
    assert_equal :unsupported_country, reason('0044 7700900123')
  end

  # Il dettaglio mostra il prefisso del paese, non lo zero-zero di uscita.
  def test_il_dettaglio_del_numero_estero_mostra_il_prefisso
    assert_equal '+3361...', @n.normalize('0033 612345678').detail
  end

  def test_prefisso_nazionale_non_valido
    assert_equal :unknown_prefix, reason('1234567890')
  end

  def test_troppo_corto_e_troppo_lungo
    assert_equal :too_short, reason('347123')
    assert_equal :too_long, reason('3471234567890123')
  end

  def test_lo_scarto_conserva_il_valore_originale
    result = @n.normalize('  347/12 ')
    refute result.ok?
    assert_equal '  347/12 ', result.raw
  end
end

class ReportTest < Minitest::Test
  INPUT = [
    '+39 347 123 4567',       # accettato
    '3471234567',             # duplicato del precedente
    '049/8765432',            # fisso accettato
    '0498765432 int. 5',      # duplicato del fisso
    '3489876543',             # accettato
    '',                       # scarto: vuoto
    'n.d.',                   # scarto: nessuna cifra
    '347123',                 # scarto: troppo corto
    '+33 612345678',          # scarto: estero
    '3401112222 / 3403334444' # scarto: due numeri
  ].freeze

  def setup
    @report = PhoneListNormalizer::Normalizer.new.call(INPUT)
  end

  def test_i_totali_quadrano_con_gli_input
    assert_equal INPUT.size, @report.total
    assert_equal INPUT.size,
                 @report.accepted.size + @report.duplicates_removed + @report.rejected.size
  end

  def test_accettati_senza_duplicati
    assert_equal ['+393471234567', '+390498765432', '+393489876543'],
                 @report.accepted.map(&:e164)
    assert_equal 2, @report.duplicates_removed
  end

  def test_occorrenze_e_valore_originale
    numero = @report.accepted.find { |n| n.e164 == '+393471234567' }
    assert_equal 2, numero.occurrences
    assert_equal '+39 347 123 4567', numero.first_raw
  end

  def test_suddivisione_mobile_fisso
    assert_equal 2, @report.mobile.size
    assert_equal 1, @report.landline.size
  end

  def test_tutti_gli_scarti_hanno_motivo_e_originale
    assert_equal 5, @report.rejected.size
    @report.rejected.each do |r|
      refute_nil r.reason
      refute_nil r.raw
      refute_empty r.reason_label
    end
  end

  def test_scarti_raggruppati_per_motivo
    assert_equal %i[blank no_digits too_short unsupported_country multiple_numbers].sort,
                 @report.rejected_by_reason.keys.sort
  end

  def test_righe_csv_hanno_intestazione
    assert_equal %w[e164 tipo occorrenze primo_valore_originale], @report.accepted_rows.first
    assert_equal %w[valore_originale motivo dettaglio], @report.rejected_rows.first
    assert_equal @report.accepted.size + 1, @report.accepted_rows.size
    assert_equal @report.rejected.size + 1, @report.rejected_rows.size
  end

  def test_riepilogo_stampabile
    summary = @report.summary
    assert_includes summary, "letti:        #{INPUT.size}"
    assert_includes summary, 'accettati:    3'
    assert_includes summary, 'scartati:     5'
  end
end
