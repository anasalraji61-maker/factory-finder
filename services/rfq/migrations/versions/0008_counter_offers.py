"""counter offers: offers.parent_offer_id (a buyer counter offer points at the seller offer it answers)

Revision ID: 0008
Revises: 0007
Create Date: 2026-12-14 00:00:00
"""
from alembic import op
import sqlalchemy as sa


revision = '0008'
down_revision = '0007'
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table('offers', schema=None) as batch_op:
        batch_op.add_column(sa.Column('parent_offer_id', sa.String(length=40), nullable=True))
        batch_op.create_foreign_key(
            'fk_offers_parent_offer_id', 'offers', ['parent_offer_id'], ['id'],
        )
        batch_op.create_index('ix_offers_parent_offer_id', ['parent_offer_id'], unique=False)


def downgrade() -> None:
    with op.batch_alter_table('offers', schema=None) as batch_op:
        batch_op.drop_index('ix_offers_parent_offer_id')
        batch_op.drop_constraint('fk_offers_parent_offer_id', type_='foreignkey')
        batch_op.drop_column('parent_offer_id')
