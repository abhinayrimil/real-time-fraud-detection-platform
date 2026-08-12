import pytest

pyspark = pytest.importorskip("pyspark")

from conftest import load_module

salting = load_module("salting", "spark/salting.py")


@pytest.fixture(scope="module")
def spark():
    from pyspark.sql import SparkSession

    session = SparkSession.builder.master("local[1]").appName("test-salting").getOrCreate()
    yield session
    session.stop()


def test_salt_skewed_df_adds_salted_column(spark):
    df = spark.createDataFrame([("m1", 100.0)], ["merchant_id", "amount"])
    salted = salting.salt_skewed_df(df, "merchant_id")
    assert "salted_merchant_id" in salted.columns
    assert salted.count() == 1


def test_explode_dimension_df_replicates_across_salt_factor(spark):
    dim = spark.createDataFrame([("m1", 0.02), ("m2", 0.10)], ["merchant_id", "chargeback_rate"])
    exploded = salting.explode_dimension_df(dim, "merchant_id")
    assert exploded.count() == 2 * salting.SALT_FACTOR


def test_salted_join_preserves_fact_row_count(spark):
    fact = spark.createDataFrame([("m1", 100.0), ("m1", 50.0), ("m2", 25.0)], ["merchant_id", "amount"])
    dim = spark.createDataFrame([("m1", 0.02), ("m2", 0.10)], ["merchant_id", "chargeback_rate"])
    joined = salting.salted_join(fact, dim, "merchant_id")
    assert joined.count() == 3
    assert "chargeback_rate" in joined.columns
