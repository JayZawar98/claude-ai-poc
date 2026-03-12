import psycopg2
from psycopg2 import pool
from contextlib import contextmanager
import logging
from typing import Generator
import os

# Configure logging
logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

class Database:
    _connection_pool = None

    @classmethod
    def initialize(cls, **kwargs):
        """
        Initialize the connection pool.
        kwargs should match psycopg2.connect arguments (host, user, password, dbname, etc.)
        """
        try:
            cls._connection_pool = psycopg2.pool.SimpleConnectionPool(
                minconn=1,
                maxconn=20,
                **kwargs
            )
            logger.info("Database connection pool created successfully.")
        except Exception as e:
            logger.error(f"Error creating connection pool: {e}")
            raise

    @classmethod
    @contextmanager
    def get_connection(cls) -> Generator:
        """
        Get a connection from the pool. Use as a context manager.
        """
        if cls._connection_pool is None:
            raise Exception("Database connection pool strictly not initialized. Call Database.initialize() first.")
        
        conn = cls._connection_pool.getconn()
        try:
            yield conn
        finally:
            cls._connection_pool.putconn(conn)

    @classmethod
    @contextmanager
    def get_cursor(cls, commit: bool = False) -> Generator:
        """
        Get a cursor from a pooled connection.
        If commit=True, commits the transaction on exit.
        """
        if cls._connection_pool is None:
            # Fallback for testing/mocking if needed, or strict fail
             raise Exception("Database not initialized")

        conn = cls._connection_pool.getconn()
        cursor = conn.cursor()
        try:
            yield cursor
            if commit:
                conn.commit()
        except Exception as e:
            conn.rollback()
            raise e
        finally:
            cursor.close()
            cls._connection_pool.putconn(conn)

    @classmethod
    def close_all(cls):
        if cls._connection_pool:
            cls._connection_pool.closeall()
            logger.info("Database connection pool closed.")
