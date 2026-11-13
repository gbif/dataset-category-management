SELECT
    datasetkey,
    samplingprotocol,
    eventremarks,
    fieldnotes,
    samplingeffort,
    COUNT(*) AS occurrencecount
FROM occurrence
GROUP BY datasetkey, samplingprotocol, eventremarks, fieldnotes, samplingeffort
