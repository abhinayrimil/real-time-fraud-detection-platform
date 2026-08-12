"""Key salting for skewed joins — FINSEC-FRAUD-RT-01's nightly batch join
against MerchantRiskProfile is skewed by high-volume merchants (a handful
of major retailers dwarf the long tail), which spills a join to a single
partition/executor without this.

Technique: add a random salt suffix to the skewed side's join key, explode
the (small) dimension table across the same salt range so every salted key
has a match, then join on the salted key instead of the raw one. This
fans the skewed key out across SALT_FACTOR partitions instead of one.

pyspark is imported lazily inside each function so this module (and its
self-check) can be imported without pyspark installed.
"""

SALT_FACTOR = 8


def salt_skewed_df(df, skewed_col: str, salted_col: str = None):
    """Add a random salt suffix (0..SALT_FACTOR-1) to the skewed join key."""
    from pyspark.sql.functions import col, concat, floor, lit, rand

    salted_col = salted_col or f"salted_{skewed_col}"
    return df.withColumn(salted_col, concat(col(skewed_col), lit("_"), floor(rand() * SALT_FACTOR)))


def explode_dimension_df(dim_df, key_col: str, salted_col: str = None):
    """Replicate a (small) dimension table across the full salt range so
    every salted key on the fact-table side has a matching row."""
    from pyspark.sql.functions import col, concat, expr, lit

    salted_col = salted_col or f"salted_{key_col}"
    return (
        dim_df.withColumn("salt_array", expr(f"sequence(0, {SALT_FACTOR - 1})"))
        .withColumn("salt", expr("explode(salt_array)"))
        .withColumn(salted_col, concat(col(key_col), lit("_"), col("salt")))
        .drop("salt_array", "salt")
    )


def salted_join(fact_df, dim_df, key_col: str, how: str = "left"):
    """Join fact_df (skewed on key_col) against dim_df (small dimension
    table) without spilling to a single partition."""
    salted_col = f"salted_{key_col}"
    salted_fact = salt_skewed_df(fact_df, key_col, salted_col)
    salted_dim = explode_dimension_df(dim_df, key_col, salted_col)
    return salted_fact.join(salted_dim.drop(key_col), on=salted_col, how=how).drop(salted_col)


if __name__ == "__main__":
    try:
        from pyspark.sql import SparkSession

        spark = SparkSession.builder.master("local[1]").appName("selfcheck").getOrCreate()
        fact = spark.createDataFrame([("m1", 100.0), ("m1", 50.0), ("m2", 25.0)], ["merchant_id", "amount"])
        dim = spark.createDataFrame([("m1", 0.02), ("m2", 0.10)], ["merchant_id", "chargeback_rate"])

        salted_fact = salt_skewed_df(fact, "merchant_id")
        assert salted_fact.count() == 3
        assert "salted_merchant_id" in salted_fact.columns

        exploded_dim = explode_dimension_df(dim, "merchant_id")
        assert exploded_dim.count() == 2 * SALT_FACTOR

        joined = salted_join(fact, dim, "merchant_id")
        assert joined.count() == 3
        assert "chargeback_rate" in joined.columns
        print("salting self-check passed:", joined.columns)
        spark.stop()
    except ImportError:
        print("pyspark not installed — skipping runtime self-check.")
        assert SALT_FACTOR == 8
