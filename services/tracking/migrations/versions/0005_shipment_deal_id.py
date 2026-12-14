"""shipment deal_id column (backfilled) + owner/deal lookup index

Revision ID: 0005
Revises: 0004
Create Date: 2026-12-14 07:30:00
"""
import json

import sqlalchemy as sa
from alembic import op


revision = '0005'
down_revision = '0004'
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table('shipments', schema=None) as batch_op:
        batch_op.add_column(sa.Column('deal_id', sa.String(length=64), nullable=True))
    conn = op.get_bind()
    shipments = sa.table('shipments', sa.column('id', sa.String), sa.column('data', sa.Text),
                         sa.column('deal_id', sa.String))
    last_id = ''
    while True:  # keyset-paged backfill from the JSON aggregate
        rows = conn.execute(sa.select(shipments.c.id, shipments.c.data).where(
            shipments.c.id > last_id).order_by(shipments.c.id).limit(500)).all()
        if not rows:
            break
        for sid, data in rows:
            deal_id = json.loads(data).get('deal_id')
            if deal_id:
                conn.execute(shipments.update().where(shipments.c.id == sid).values(deal_id=deal_id))
        last_id = rows[-1][0]
    with op.batch_alter_table('shipments', schema=None) as batch_op:
        batch_op.create_index('ix_shipments_owner_deal', ['owner_id', 'deal_id'], unique=False)


def downgrade() -> None:
    with op.batch_alter_table('shipments', schema=None) as batch_op:
        batch_op.drop_index('ix_shipments_owner_deal')
        batch_op.drop_column('deal_id')
