# frozen_string_literal: true

# Build synthetic input directly from CSV so extensions and malformed rows
# survive without a round trip through the roster writer.
module BulkArchive
  def bulk_archive(files, profile: Meibo.default_profile, properties: {})
    modes = files.keys.to_h { |attribute| [attribute, "bulk"] }
    manifest = Meibo::Manifest.new(**profile.manifest_properties, **modes, **properties)
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry(Meibo::Manifest.filename)
      zip.write(Meibo::Manifest.header_fields.to_csv)
      manifest.to_a.each { |row| zip.write(row.to_csv) }
      files.each do |attribute, csv|
        zip.put_next_entry(Meibo::Manifest.filename_for(attribute))
        zip.write(csv)
      end
    end.tap(&:rewind)
  end

  def table_csv(model, rows, extensions: [])
    columns = model.attribute_names + extensions
    CSV.generate do |csv|
      csv << (model.header_fields + extensions)
      rows.each { |row| csv << row.values_at(*columns) }
    end
  end
end
